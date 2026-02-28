# Hydroponic Dosing Controller — Quint Specification

Formal model of a pH + nutrient dosing system with safety limits, sensor fault detection, and dosing order constraints.

## Files

- `hydroponics.qnt` — Main specification (types, state machine, pure functions, invariants, tests)
- `hydroponics_witnesses.qnt` — Witness scenarios for verifying state reachability

## Prerequisites

```
npm install -g @informalsystems/quint
```

## Commands

### Typecheck

```
quint typecheck specs/hydroponics.qnt
quint typecheck specs/hydroponics_witnesses.qnt
```

### Run tests

```
quint test specs/hydroponics.qnt
```

### Run a single test

```
quint test specs/hydroponics.qnt --match=sensorFaultTest
```

### Check safety invariants

```
quint run specs/hydroponics.qnt --invariant=safetyInvariant --max-steps=20 --max-samples=10000
```

Individual invariants:

```
quint run specs/hydroponics.qnt --invariant=dailyDoseCapRespected --max-steps=20
quint run specs/hydroponics.qnt --invariant=intervalDoseLimitRespected --max-steps=20
quint run specs/hydroponics.qnt --invariant=noDosingDuringSensorFault --max-steps=20
quint run specs/hydroponics.qnt --invariant=healthySensorImpliesValidPh --max-steps=20
```

### Run witnesses

A witness is an invariant that **should be violated**. Violation proves the state is reachable.

Run a single witness:

```
quint run specs/hydroponics_witnesses.qnt \
  --main=HydroponicsWitnesses \
  --invariant=neverMonitoring \
  --max-steps=20 --max-samples=10000
```

Run all witnesses:

```bash
for w in neverMonitoring neverWaitingMix neverSensorFault \
         neverNutrientDose neverPhUpDose neverPhDownDose \
         neverPhPhase neverDosingComplete \
         neverHitIntervalLimit \
         neverPhOutOfRange neverPpmOutOfRange \
         neverBlueLed neverGreenLed neverRedLed \
         neverRecoverFromFault; do
  printf "%-30s " "$w"
  result=$(quint run specs/hydroponics_witnesses.qnt \
    --main=HydroponicsWitnesses \
    --invariant="$w" \
    --max-steps=20 --max-samples=10000 2>&1)
  if echo "$result" | grep -q "violated"; then
    echo "VIOLATED (reachable)"
  else
    echo "SATISFIED (unreachable)"
  fi
done
```

### Simulate a random execution

```
quint run specs/hydroponics.qnt --max-steps=30 --verbosity=3
```
