# Duty cycle check

The question: does a new duty cycle make this motor too hot? The analysis
`PartialDutyCycleCheckAnalysis` runs a fitted thermal model over the cycle and compares
the winding and magnet peaks with their limits.

## Data split

The dataset has 69 measured cycles. The split was fixed before any fit
([split.json](../assets/data/split.json)).

| Use | Cycles |
|---|---|
| Fit | 5: 79, 20, 27, 65, 75 |
| Select the decision rule | 10: 2, 5, 6, 24, 36, 44, 47, 51, 71, 72 |
| Test, scored one time | 54 |

The app shows cycles from the second group. None of them is a test cycle.

![Predicted and measured temperatures of cycle 71](../assets/duty_cycle_71.png)

## Decision rule

1. If more than 5 % of the time is outside the torque and speed range of the fitted
   cycles, the answer is *bench test*.
2. If a predicted peak is within the allowance of its limit, the answer is *bench test*.
   The allowance is 8 °C for the winding and 5 °C for the magnet.
3. Otherwise the answer is *too hot* or *within limits*.

The limits, 120 °C for the winding and 90 °C for the magnet, are example values. They are
parameters of the analysis. The allowances belong to these fits: set them again after a new fit.

## Results on the 54 test cycles

| Model | Fit | Mean RMS error, winding / magnet | Correct, too hot or not | Clear answers | Wrong clear answers | Bench test |
|---|---|---|---|---|---|---|
| Neural network | one cycle | 4.9 / 4.5 °C | 47 | 16 | 0 | 38 |
| Neural network | five cycles | 2.2 / 2.5 °C | 50 | 33 | 0 | 21 |
| Formulas | one cycle | 3.2 / 4.1 °C | 50 | 15 | 0 | 39 |
| Formulas | five cycles | 2.2 / 2.8 °C | 51 | 32 | 0 | 22 |

"Correct" compares the predicted peaks with the limits, without an allowance. Scores for each
cycle are in `assets/data/test_scores_*.csv`.

- Three of the four wrong predictions of the five-cycle network missed an overheated winding, by
  about 2 °C. The rule asks for a bench test for all four.
- The peak error of that model is between 5.5 °C too low and 22.6 °C too high.
- The formulas do as well as the networks on this motor, and fit in minutes. The networks help when
  the form of a loss or a heat path is not known.

![Predicted winding temperature of two test cycles](../assets/duty_cycle_pair.gif)

The animation shows cycle 63 and cycle 73 until the peak of cycle 73. That winding is above 120 °C
for about 3 minutes. Peaks, predicted and measured: 101 and 105 °C (cycle 63), 129 and 132 °C
(cycle 73).

## The four wrong predictions

This review was done after the final score, with the saved results of the five-cycle network.

| Cycle | Predicted peak | Measured peak | Time above 120 °C | Error |
|---|---|---|---|---|
| 43 | 118.0 °C | 122.1 °C | 55 s | missed |
| 70 | 117.8 °C | 120.6 °C | 8.5 s | missed |
| 80 | 118.6 °C | 121.1 °C | 17 s | missed |
| 30 | 120.9 °C | 114.3 °C | 0 s | false alarm |

**The three missed cycles** go above the limit for less than one minute, and the predicted peak is
2.5 to 4.1 °C too low. The model has peak errors of up to 3.6 °C in its own training cycles, so more
training time on the same data is not a likely correction. Possible causes, not proven: the model has
one temperature for the full winding, and the fit uses the mean error of a full cycle, so a peak of a
few seconds has almost no effect.

**The false alarm** occurs at high torque and low speed. In the ten test cycles with their peak in this
range (more than 150 Nm, less than 1500 rpm), the mean peak error is 7.7 °C. In the other 44 it is
2.0 °C. The formula model has 4.1 °C in this range. The limits of the range were selected after the
results were known. Only 37 minutes of the 23 hours of training data are at more than 150 Nm and less
than 1100 rpm. Training cycles in this range are the most likely correction, but this is not tested.

**More cycles in general did not help the formula model.** Two fits added five rule-selection cycles
each to the five training cycles, and were scored on the other five. The mean peak error of the winding
was 2.2 °C with five cycles and 2.4 °C with ten. This test was not done with the networks. To repeat it,
set `FIT_CYCLES`, for example `FIT_CYCLES=79,20,27,65,75,2,6,36,47,71`, and use `scripts/fit_five.jl`.

## Limits

- One motor with its cooling. A different motor needs new measurements and a new fit.
- The inputs are measured currents and voltages. Calculated ones add an error that is not tested here.
- Each run starts from the measured temperatures. The effect of an error in them is not tested.
- The networks can give a small loss at zero current, so do not use that model for long periods with the
  motor off.
- For all four fits the optimizer stopped without reporting convergence. The measure of quality is
  the test score, not the optimizer status.

## Repeat the fits

Download `measures_v2.csv` (see [Data](../README.md#data)), then:

```bash
J="julia +dyad-3.6.0 --project"
$J scripts/prepare_data.jl --source measures_v2.csv --out-dir runs/profiles --profiles 79,20,27,65,75

# Neural network: cycle 79 alone, refined, then all five
$J -t 8 scripts/train_profile79.jl                                   # about 17 h
export FIT_MAXITERS=3000 FIT_MAXTIME=21600
FIT_CYCLES=79 $J -t 24 scripts/fit_five.jl tnn runs/fit79/calibrated_params.csv tnn_one   # about 36 min
$J -t 24 scripts/fit_five.jl tnn runs/fit79/calibrated_params.csv tnn                    # about 5.5 h

# Formulas: the best of four starts (1 to 4), then all five cycles
$J -t 2 scripts/fit_simple.jl 1
$J -t 4 scripts/fit_five.jl simple runs/fit79_simple/start_1.csv simple_1                # about 90 s
```

The shipped fits are the best results of `tnn_one`, `tnn` and the formula fit with the lowest
training error (start 2). `fits.toml` lists the checksum and cycles of each shipped fit: add a line
for a new one. `scripts/fitted_conditions.jl` writes the torque and speed range of the fitted
cycles, and `scripts/score_cycles.jl` scores many cycles with one command. It refuses the test
cycles unless `SCORE_TEST=yes` is set.
