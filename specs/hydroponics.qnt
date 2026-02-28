// Hydroponic Dosing Controller
// Based on: ph.py, calibration.json, docs/ft232h-adc-wiring.html
//
// Models a pH + nutrient dosing system with:
//   - pH monitoring via ADS1115 ADC + pH probe
//   - pH-up and pH-down pump control
//   - Nutrient/PPM monitoring and dosing
//   - Safety limits (max dose per interval, min wait, daily caps)
//   - Sensor fault detection (out-of-range, stuck readings)
//   - Dosing order constraints (nutrients before pH, mixing waits)
module Hydroponics {

  // ============================================================
  // TYPES
  // ============================================================

  /// System operating mode
  type Mode =
    | Idle
    | Monitoring
    | Dosing
    | WaitingMix
    | Calibrating
    | SensorFault

  /// Which pump is being activated
  type PumpId =
    | PhUpPump
    | PhDownPump
    | NutrientPump

  /// pH range classification
  type PhStatus =
    | PhLow       // below PH_LOW threshold  (too acidic)
    | PhOk        // within acceptable range
    | PhHigh      // above PH_HIGH threshold (too alkaline)

  /// PPM/nutrient range classification
  type PpmStatus =
    | PpmLow      // below target — needs nutrients
    | PpmOk       // within acceptable range
    | PpmHigh     // above target — dilute or wait

  /// Sensor health status
  type SensorHealth =
    | Healthy
    | OutOfRange         // voltage outside physical bounds
    | StuckReading       // same value for too many consecutive reads
    | CalibrationStale   // calibration older than max age

  /// Which dosing phase we're in (nutrients must come before pH)
  type DosingPhase =
    | NutrientPhase
    | PhPhase
    | DosingComplete

  /// Calibration data (two-point linear: pH = ph_offset + (v_offset - voltage) / slope)
  type Calibration = {
    ph_offset: int,    // reference pH * 100 (fixed-point, e.g. 700 = pH 7.00)
    v_offset: int,     // reference voltage * 10000 (e.g. 15000 = 1.5000V)
    slope: int,        // slope * 10000 (V per pH unit, e.g. 1714 = 0.1714)
    age_ticks: int     // ticks since last calibration
  }

  /// A single sensor reading snapshot
  type SensorReading = {
    ph_voltage: int,   // raw voltage * 10000
    ppm_voltage: int   // raw voltage * 10000
  }

  /// Dosing event for history tracking
  type DoseRecord = {
    pump: PumpId,
    amount: int,       // dose units
    tick: int          // when it happened
  }

  /// Full system state (State Type Pattern)
  type State = {
    mode: Mode,
    tick: int,

    // Sensor readings (fixed-point * 100 for pH, raw for PPM)
    ph_value: int,              // current pH * 100 (e.g. 582 = 5.82)
    ppm_value: int,             // current PPM
    ph_voltage: int,            // raw voltage * 10000
    ppm_voltage: int,           // raw voltage * 10000

    // Sensor health
    ph_health: SensorHealth,
    ppm_health: SensorHealth,
    ph_consecutive_same: int,   // count of identical consecutive pH reads
    ppm_consecutive_same: int,  // count of identical consecutive PPM reads
    last_ph_voltage: int,       // previous pH voltage for stuck detection
    last_ppm_voltage: int,      // previous PPM voltage for stuck detection

    // Calibration
    ph_cal: Calibration,
    ppm_cal: Calibration,

    // Dosing state
    dosing_phase: DosingPhase,
    mix_wait_remaining: int,    // ticks until mixing is complete
    doses_this_interval: int,   // doses given in current interval
    dose_total_today: int,      // total dose units today
    last_dose_tick: int,        // tick of most recent dose
    dose_history: List[DoseRecord],

    // LED output (bitmask: bit0=red, bit1=green, bit2=blue)
    led_output: int
  }

  // ============================================================
  // CONSTANTS
  // ============================================================

  // pH thresholds (* 100)
  pure val PH_LOW = 500          // 5.00
  pure val PH_HIGH = 600         // 6.00
  pure val PH_MIN_VALID = 0      // 0.00 — below = sensor fault
  pure val PH_MAX_VALID = 1400   // 14.00 — above = sensor fault

  // PPM thresholds
  pure val PPM_LOW = 800
  pure val PPM_HIGH = 1200
  pure val PPM_MIN_VALID = 0
  pure val PPM_MAX_VALID = 3000

  // Safety limits
  pure val MAX_DOSES_PER_INTERVAL = 3   // max consecutive doses before forced wait
  pure val MAX_DAILY_DOSE_UNITS = 50    // daily dosing cap
  pure val MIN_DOSE_WAIT_TICKS = 5      // min ticks between any two doses
  pure val MIX_WAIT_TICKS = 10          // ticks to wait after dosing for mixing
  pure val STUCK_READING_THRESHOLD = 10 // consecutive identical reads = fault
  pure val MAX_CALIBRATION_AGE = 1000   // ticks before calibration is stale

  // Dose amounts
  pure val PH_DOSE_AMOUNT = 1
  pure val NUTRIENT_DOSE_AMOUNT = 2

  // LED bitmask values
  pure val LED_OFF = 0
  pure val LED_RED = 1
  pure val LED_GREEN = 2
  pure val LED_BLUE = 4

  // Voltage bounds (* 10000) — physical limits of ADS1115 at PGA ±4.096V
  pure val VOLTAGE_MIN = 0
  pure val VOLTAGE_MAX = 40960

  // ============================================================
  // PURE FUNCTIONS — all business logic here
  // ============================================================

  /// Convert raw voltage to pH using calibration (fixed-point arithmetic)
  /// pH = ph_offset + (v_offset - voltage) * 100 / slope
  pure def voltageToPh(voltage: int, cal: Calibration): int = {
    if (cal.slope == 0) 0
    else cal.ph_offset + (cal.v_offset - voltage) * 100 / cal.slope
  }

  /// Classify pH value into status
  pure def classifyPh(ph: int): PhStatus = {
    if (ph < PH_LOW) PhLow
    else if (ph > PH_HIGH) PhHigh
    else PhOk
  }

  /// Classify PPM value into status
  pure def classifyPpm(ppm: int): PpmStatus = {
    if (ppm < PPM_LOW) PpmLow
    else if (ppm > PPM_HIGH) PpmHigh
    else PpmOk
  }

  /// Determine LED output from pH status
  pure def phStatusToLed(status: PhStatus): int = {
    match status {
      | PhLow => LED_BLUE
      | PhOk => LED_GREEN
      | PhHigh => LED_RED
    }
  }

  /// Check if a voltage is within valid physical range
  pure def isVoltageValid(v: int): bool = {
    v >= VOLTAGE_MIN and v <= VOLTAGE_MAX
  }

  /// Check if a pH value is within valid range
  pure def isPhValid(ph: int): bool = {
    ph >= PH_MIN_VALID and ph <= PH_MAX_VALID
  }

  /// Check if a PPM value is within valid range
  pure def isPpmValid(ppm: int): bool = {
    ppm >= PPM_MIN_VALID and ppm <= PPM_MAX_VALID
  }

  /// Detect sensor health from voltage and consecutive-same count
  pure def checkSensorHealth(
    voltage: int,
    value_valid: bool,
    consecutive_same: int,
    cal_age: int
  ): SensorHealth = {
    if (not(isVoltageValid(voltage))) OutOfRange
    else if (not(value_valid)) OutOfRange
    else if (consecutive_same >= STUCK_READING_THRESHOLD) StuckReading
    else if (cal_age >= MAX_CALIBRATION_AGE) CalibrationStale
    else Healthy
  }

  /// Check whether dosing is allowed right now (safety gating)
  pure def canDose(state: State): bool = {
    and {
      state.mode == Monitoring,
      state.ph_health == Healthy,
      state.ppm_health == Healthy,
      state.doses_this_interval < MAX_DOSES_PER_INTERVAL,
      state.dose_total_today < MAX_DAILY_DOSE_UNITS,
      state.tick - state.last_dose_tick >= MIN_DOSE_WAIT_TICKS,
    }
  }

  /// Determine which pump to activate (if any) given current readings and dosing phase.
  /// Returns the pump to activate, or none if no dosing needed.
  /// Nutrients are always dosed before pH to avoid pH drift from nutrient addition.
  pure def selectPump(state: State): Set[PumpId] = {
    if (not(canDose(state))) Set()
    else match state.dosing_phase {
      | NutrientPhase =>
        match classifyPpm(state.ppm_value) {
          | PpmLow => Set(NutrientPump)
          | _ => Set()  // nutrients OK, move to pH phase (handled by action)
        }
      | PhPhase =>
        match classifyPh(state.ph_value) {
          | PhLow => Set(PhUpPump)    // too acidic → raise pH
          | PhHigh => Set(PhDownPump) // too alkaline → lower pH
          | PhOk => Set()             // pH OK, dosing complete
        }
      | DosingComplete => Set()
    }
  }

  /// Compute new calibration from two reference points (two-point calibration)
  /// v1, v2 are voltages * 10000; ph1, ph2 are pH * 100
  pure def computeCalibration(ph1: int, v1: int, ph2: int, v2: int): Calibration = {
    val new_slope = if (ph2 == ph1) 1 else (v1 - v2) * 100 / (ph2 - ph1)
    {
      ph_offset: ph1,
      v_offset: v1,
      slope: new_slope,
      age_ticks: 0
    }
  }

  /// Compute updated consecutive-same count
  pure def updateConsecutiveSame(prev_voltage: int, new_voltage: int, count: int): int = {
    if (prev_voltage == new_voltage) count + 1
    else 0
  }

  /// Get dose amount for a pump
  pure def doseAmountFor(pump: PumpId): int = {
    match pump {
      | NutrientPump => NUTRIENT_DOSE_AMOUNT
      | _ => PH_DOSE_AMOUNT
    }
  }

  /// Pure: process a sensor reading and return updated state
  pure def processSensorReading(state: State, reading: SensorReading): State = {
    val new_ph = voltageToPh(reading.ph_voltage, state.ph_cal)
    val new_ph_consec = updateConsecutiveSame(
      state.last_ph_voltage, reading.ph_voltage, state.ph_consecutive_same
    )
    val new_ppm_consec = updateConsecutiveSame(
      state.last_ppm_voltage, reading.ppm_voltage, state.ppm_consecutive_same
    )
    val new_ph_health = checkSensorHealth(
      reading.ph_voltage, isPhValid(new_ph), new_ph_consec, state.ph_cal.age_ticks
    )
    val new_ppm_health = checkSensorHealth(
      reading.ppm_voltage, isPpmValid(state.ppm_value), new_ppm_consec, state.ppm_cal.age_ticks
    )
    val any_fault = new_ph_health != Healthy or new_ppm_health != Healthy
    val new_mode = if (any_fault) SensorFault else Monitoring
    val new_led = if (any_fault) LED_RED
      else phStatusToLed(classifyPh(new_ph))
    {
      ...state,
      ph_voltage: reading.ph_voltage,
      ppm_voltage: reading.ppm_voltage,
      ph_value: new_ph,
      // PPM conversion would go here — simplified to pass-through for now
      ppm_value: reading.ppm_voltage,
      ph_consecutive_same: new_ph_consec,
      ppm_consecutive_same: new_ppm_consec,
      last_ph_voltage: reading.ph_voltage,
      last_ppm_voltage: reading.ppm_voltage,
      ph_health: new_ph_health,
      ppm_health: new_ppm_health,
      mode: new_mode,
      led_output: new_led,
      tick: state.tick + 1,
      ph_cal: { ...state.ph_cal, age_ticks: state.ph_cal.age_ticks + 1 },
      ppm_cal: { ...state.ppm_cal, age_ticks: state.ppm_cal.age_ticks + 1 },
    }
  }

  /// Pure: apply a dose and return updated state
  pure def applyDose(state: State, pump: PumpId): State = {
    val amount = doseAmountFor(pump)
    val record: DoseRecord = { pump: pump, amount: amount, tick: state.tick }
    {
      ...state,
      mode: WaitingMix,
      mix_wait_remaining: MIX_WAIT_TICKS,
      doses_this_interval: state.doses_this_interval + 1,
      dose_total_today: state.dose_total_today + amount,
      last_dose_tick: state.tick,
      dose_history: state.dose_history.append(record),
    }
  }

  /// Pure: advance mixing wait timer.
  /// After mixing completes, return to Monitoring in the SAME phase
  /// so the system can re-check levels and dose again if still off.
  pure def advanceMixing(state: State): State = {
    val remaining = state.mix_wait_remaining - 1
    if (remaining <= 0) {
      { ...state, mode: Monitoring, mix_wait_remaining: 0 }
    } else {
      { ...state, mix_wait_remaining: remaining }
    }
  }

  // ============================================================
  // STATE VARIABLES
  // ============================================================

  var state: State

  // ============================================================
  // INVARIANTS — safety properties that must always hold
  // ============================================================

  /// Safety: daily dosing cap is never exceeded
  val dailyDoseCapRespected = state.dose_total_today <= MAX_DAILY_DOSE_UNITS

  /// Safety: interval dose limit is never exceeded
  val intervalDoseLimitRespected = state.doses_this_interval <= MAX_DOSES_PER_INTERVAL

  /// Safety: no dosing happens when any sensor is faulted
  val noDosingDuringSensorFault = {
    (state.ph_health != Healthy or state.ppm_health != Healthy)
      implies state.mode != Dosing
  }

  /// Safety: no dosing happens while mixing
  val noDosingWhileMixing = {
    state.mode == WaitingMix implies state.mix_wait_remaining > 0
  }

  /// Safety: nutrients are always dosed before pH adjustment
  val nutrientsBeforePh = {
    // If we're in PhPhase, we must have passed through NutrientPhase
    // (dosing_phase only advances forward)
    state.dosing_phase != NutrientPhase or state.mode != Dosing or
      selectPump(state).subseteq(Set(NutrientPump))
  }

  /// Safety: pH value is within physically possible range when sensor is healthy
  val healthySensorImpliesValidPh = {
    state.ph_health == Healthy implies isPhValid(state.ph_value)
  }

  /// Combined invariant
  val safetyInvariant = and {
    dailyDoseCapRespected,
    intervalDoseLimitRespected,
    noDosingDuringSensorFault,
    healthySensorImpliesValidPh,
  }

  // ============================================================
  // ACTIONS — thin wrappers updating state
  // ============================================================

  val initialCalibration: Calibration = {
    ph_offset: 700,      // pH 7.00
    v_offset: 15000,     // 1.5000V
    slope: 1714,         // 0.1714 V/pH
    age_ticks: 0
  }

  action init = {
    state' = {
      mode: Idle,
      tick: 0,
      ph_value: 700,
      ppm_value: 1000,
      ph_voltage: 15000,
      ppm_voltage: 15000,
      ph_health: Healthy,
      ppm_health: Healthy,
      ph_consecutive_same: 0,
      ppm_consecutive_same: 0,
      last_ph_voltage: 0,
      last_ppm_voltage: 0,
      ph_cal: initialCalibration,
      ppm_cal: initialCalibration,
      dosing_phase: NutrientPhase,
      mix_wait_remaining: 0,
      doses_this_interval: 0,
      dose_total_today: 0,
      last_dose_tick: -100,
      dose_history: List(),
      led_output: LED_OFF,
    }
  }

  /// Start monitoring from idle
  action startMonitoring = all {
    state.mode == Idle,
    state' = { ...state, mode: Monitoring, dosing_phase: NutrientPhase },
  }

  /// Read sensors — nondeterministic voltage values model real-world variation
  action readSensors(ph_v: int, ppm_v: int): bool = all {
    state.mode == Monitoring or state.mode == SensorFault,
    state' = processSensorReading(state, { ph_voltage: ph_v, ppm_voltage: ppm_v }),
  }

  /// Activate a pump to dose
  action dose(pump: PumpId): bool = all {
    canDose(state),
    selectPump(state).contains(pump),
    state' = applyDose(state, pump),
  }

  /// Tick while waiting for mixing
  action mixTick = all {
    state.mode == WaitingMix,
    state' = advanceMixing(state),
  }

  /// Advance dosing phase when current phase needs no dosing
  action advanceDosingPhase = all {
    state.mode == Monitoring,
    canDose(state),
    selectPump(state) == Set(),
    state.dosing_phase != DosingComplete,
    val next_phase = match state.dosing_phase {
      | NutrientPhase => PhPhase
      | PhPhase => DosingComplete
      | DosingComplete => DosingComplete
    }
    state' = { ...state, dosing_phase: next_phase },
  }

  /// Reset dosing cycle (start a new check round)
  action resetDosingCycle = all {
    state.mode == Monitoring,
    state.dosing_phase == DosingComplete,
    state' = { ...state, dosing_phase: NutrientPhase, doses_this_interval: 0 },
  }

  /// Recover from sensor fault (when readings return to normal)
  action recoverFromFault = all {
    state.mode == SensorFault,
    state.ph_health == Healthy,
    state.ppm_health == Healthy,
    state' = { ...state, mode: Monitoring },
  }

  /// Calibrate pH sensor with two reference points
  action calibratePh(ph1: int, v1: int, ph2: int, v2: int): bool = all {
    ph1 != ph2,
    state' = {
      ...state,
      mode: Idle,
      ph_cal: computeCalibration(ph1, v1, ph2, v2),
    },
  }

  /// Reset daily dosing counter (new day)
  action newDay = {
    state' = { ...state, dose_total_today: 0 }
  }

  /// Main step: nondeterministic choice of what happens next
  action step = any {
    startMonitoring,
    // Sensor readings: nondeterministic voltages within ADC range
    nondet ph_v = VOLTAGE_MIN.to(VOLTAGE_MAX).oneOf()
    nondet ppm_v = VOLTAGE_MIN.to(VOLTAGE_MAX).oneOf()
    readSensors(ph_v, ppm_v),
    // Dosing
    nondet pump = Set(PhUpPump, PhDownPump, NutrientPump).oneOf()
    dose(pump),
    advanceDosingPhase,
    resetDosingCycle,
    // Mixing
    mixTick,
    // Fault recovery
    recoverFromFault,
    // Daily reset
    newDay,
  }

  // ============================================================
  // TEST SCENARIOS — witness runs to verify reachability
  // ============================================================

  /// Test: can reach monitoring state
  run canMonitorTest = {
    init.then(startMonitoring)
  }

  /// Test: can read a sensor and get valid pH
  run canReadSensorTest = {
    init
      .then(startMonitoring)
      .then(readSensors(15000, 10000))
  }

  /// Test: can detect sensor fault from out-of-range voltage
  run sensorFaultTest = {
    init
      .then(startMonitoring)
      .then(readSensors(50000, 10000))  // 5V exceeds 4.096V range
      .then(all { assert(state.mode == SensorFault), state' = state })
  }

  /// Test: can perform a nutrient dose
  run canDoseNutrientsTest = {
    init
      .then(startMonitoring)
      .then(readSensors(15000, 500))       // low PPM
      .then(dose(NutrientPump))
      .then(all { assert(state.mode == WaitingMix), state' = state })
  }

  /// Test: voltage-to-pH conversion
  run voltageToPhTest = {
    // With default cal: pH = 700 + (15000 - 15000) * 100 / 1714 = 700
    val result = voltageToPh(15000, initialCalibration)
    init.then(all { assert(result == 700), state' = state })
  }

  /// Test: two-point calibration computation
  run calibrationTest = {
    // pH 4.00 at 2.0V, pH 7.00 at 1.5V
    val cal = computeCalibration(400, 20000, 700, 15000)
    // slope = (20000 - 15000) * 100 / (700 - 400) = 500000 / 300 = 1666
    init.then(all { assert(cal.slope == 1666), state' = state })
  }

  /// Test: dosing order — nutrients OK so skip straight to PhPhase
  run dosingOrderTest = {
    init
      .then(startMonitoring)
      .then(readSensors(15000, 10000))     // PPM OK (1000), pH 7.00
      .then(advanceDosingPhase)            // nutrients OK → PhPhase
      .then(all { assert(state.dosing_phase == PhPhase), state' = state })
  }

  /// Test: dose nutrients twice (PPM still low after first dose),
  /// then advance to PhPhase once PPM is OK.
  /// This is the core loop: dose → mix → re-check → dose again → mix → OK → advance
  /// Note: pH voltage alternates (17571/17572) to avoid stuck-reading detection.
  run multiNutrientDoseTest = {
    init
      .then(startMonitoring)
      // Read: PPM low (500)
      .then(readSensors(17571, 500))          // tick 1, pH ~5.50 OK, PPM low
      .then(dose(NutrientPump))               // dose 1, last_dose_tick=1
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      // Mixing done — back to Monitoring, still in NutrientPhase
      .then(all {
        assert(state.dosing_phase == NutrientPhase),
        assert(state.mode == Monitoring),
        state' = state
      })
      // Re-check: PPM still low (600) — alternate pH voltage to avoid stuck detection
      .then(readSensors(17572, 600))          // tick 2
      .then(readSensors(17571, 600))          // tick 3
      .then(readSensors(17572, 600))          // tick 4
      .then(readSensors(17571, 600))          // tick 5
      .then(readSensors(17572, 600))          // tick 6, wait satisfied (6-1=5)
      .then(dose(NutrientPump))               // dose 2
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      // Mixing done — still NutrientPhase, check levels again
      .then(readSensors(17571, 1000))         // tick 7, PPM now OK (1000)
      .then(readSensors(17572, 1000))         // tick 8
      .then(readSensors(17571, 1000))         // tick 9
      .then(readSensors(17572, 1000))         // tick 10
      .then(readSensors(17571, 1000))         // tick 11
      // PPM OK → advance to PhPhase
      .then(advanceDosingPhase)
      .then(all {
        assert(state.dosing_phase == PhPhase),
        assert(state.doses_this_interval == 2),
        assert(state.dose_total_today == 4),   // 2 nutrient doses * 2 units
        state' = state
      })
  }

  /// Test: full cycle — nutrients (2 doses) then pH adjustment then done
  run fullCycleTest = {
    init
      .then(startMonitoring)
      // Nutrient dose
      .then(readSensors(17571, 500))          // PPM low
      .then(dose(NutrientPump))
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      // PPM now OK → advance to PhPhase
      .then(readSensors(17571, 1000))
      .then(readSensors(17571, 1000))
      .then(readSensors(17571, 1000))
      .then(readSensors(17571, 1000))
      .then(readSensors(17571, 1000))
      .then(advanceDosingPhase)
      .then(all { assert(state.dosing_phase == PhPhase), state' = state })
      // pH is 5.50 (OK) → advance to DosingComplete
      .then(advanceDosingPhase)
      .then(all { assert(state.dosing_phase == DosingComplete), state' = state })
  }

  /// Test: interval dose limit is now reachable with 3 nutrient doses.
  /// Alternates both voltages to avoid stuck-reading detection.
  run hitIntervalLimitTest = {
    init
      .then(startMonitoring)
      // Dose 1
      .then(readSensors(17571, 500))          // tick 1, PPM low
      .then(dose(NutrientPump))               // last_dose_tick=1
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      // Dose 2
      .then(readSensors(17572, 501))          // tick 2
      .then(readSensors(17571, 500))          // tick 3
      .then(readSensors(17572, 501))          // tick 4
      .then(readSensors(17571, 500))          // tick 5
      .then(readSensors(17572, 501))          // tick 6, wait satisfied
      .then(dose(NutrientPump))               // last_dose_tick=6
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      .then(mixTick).then(mixTick).then(mixTick).then(mixTick).then(mixTick)
      // Dose 3
      .then(readSensors(17571, 500))          // tick 7
      .then(readSensors(17572, 501))          // tick 8
      .then(readSensors(17571, 500))          // tick 9
      .then(readSensors(17572, 501))          // tick 10
      .then(readSensors(17571, 500))          // tick 11, wait satisfied
      .then(dose(NutrientPump))
      .then(all {
        assert(state.doses_this_interval == 3),
        assert(state.doses_this_interval == MAX_DOSES_PER_INTERVAL),
        state' = state
      })
  }

}
