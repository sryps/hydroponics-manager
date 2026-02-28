// Witness scenarios for Hydroponics spec
// Each witness is an invariant that SHOULD be violated.
//   VIOLATION = state is reachable (good)
//   SATISFIED = state is unreachable (investigate!)
//
// Run all:  for w in $(grep 'val never' specs/hydroponics_witnesses.qnt | awk '{print $2}'); do
//             echo "=== $w ===" && quint run specs/hydroponics_witnesses.qnt \
//               --main=HydroponicsWitnesses --invariant="$w" --max-steps=20 --max-samples=1000
//           done
module HydroponicsWitnesses {
  import Hydroponics.* from "./hydroponics"

  // ============================================================
  // Mode reachability
  // ============================================================

  /// W1: Can the system enter Monitoring mode?
  val neverMonitoring = state.mode != Monitoring

  /// W2: Can the system enter WaitingMix mode (dosing triggered)?
  val neverWaitingMix = state.mode != WaitingMix

  /// W3: Can the system enter SensorFault mode?
  val neverSensorFault = state.mode != SensorFault

  // ============================================================
  // Pump reachability
  // ============================================================

  /// W4: Can a nutrient dose happen?
  val neverNutrientDose = state.dose_history.length() == 0 or
    state.dose_history.select(r => match r.pump { | NutrientPump => true | _ => false }).length() == 0

  /// W5: Can a pH-up dose happen?
  val neverPhUpDose = state.dose_history.length() == 0 or
    state.dose_history.select(r => match r.pump { | PhUpPump => true | _ => false }).length() == 0

  /// W6: Can a pH-down dose happen?
  val neverPhDownDose = state.dose_history.length() == 0 or
    state.dose_history.select(r => match r.pump { | PhDownPump => true | _ => false }).length() == 0

  // ============================================================
  // Dosing phase progression
  // ============================================================

  /// W7: Can we reach PhPhase (nutrients done, adjusting pH)?
  val neverPhPhase = state.dosing_phase != PhPhase

  /// W8: Can we reach DosingComplete (full cycle done)?
  val neverDosingComplete = state.dosing_phase != DosingComplete

  // ============================================================
  // Safety limit boundaries
  // ============================================================

  /// W9: Can doses_this_interval reach the max (3)?
  /// Reachable now that phases loop: dose → mix → re-check → dose again.
  val neverHitIntervalLimit = state.doses_this_interval < MAX_DOSES_PER_INTERVAL

  // ============================================================
  // Sensor fault types
  // ============================================================

  /// W11: Can pH sensor go OutOfRange?
  val neverPhOutOfRange = state.ph_health != OutOfRange

  /// W12: Can PPM sensor go OutOfRange?
  val neverPpmOutOfRange = state.ppm_health != OutOfRange

  // ============================================================
  // LED outputs
  // ============================================================

  /// W13: Can blue LED (acidic) be active?
  val neverBlueLed = state.led_output != LED_BLUE

  /// W14: Can green LED (OK) be active?
  val neverGreenLed = state.led_output != LED_GREEN

  /// W15: Can red LED (alkaline) be active?
  val neverRedLed = state.led_output != LED_RED

  // ============================================================
  // Recovery
  // ============================================================

  /// W16: Can system reach monitoring after several ticks?
  /// Witnesses a path through multiple steps of operation
  val neverRecoverFromFault = not(
    state.mode == Monitoring and state.tick > 5
  )
}
