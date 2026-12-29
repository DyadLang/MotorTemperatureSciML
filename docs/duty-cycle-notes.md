# Technical notes: motor temperature in new duty cycles

These notes discuss the thermal model, its errors and what we learned. All results are for one permanent-magnet motor on a test bench (public Paderborn University dataset, 69 cycles, 185 hours). Unless stated, the models are fitted to five cycles.

## Model decisions

**Four temperatures.** The model has one temperature each for the magnets, the stator yoke, the stator teeth and the winding, because the dataset has one measurement for each. For each part:

`C dT/dt = P_loss + Σ G (T_other − T)`

The coolant and the ambient air are boundary temperatures. All 14 heat paths between these six nodes are included.

**Two ways to get the losses and the heat paths:**

| | Network model | Formula model |
|---|---|---|
| Fitted values | 537 | 31 |
| Winding loss | learned | current squared, rises with copper temperature, plus an AC part with speed squared |
| Iron loss | learned | voltage squared, plus a part with speed |
| Magnet loss | learned | speed squared, with and without load current |
| Heat paths | learned, change with all inputs | constant, but the paths to the magnets increase with speed |

Losses, heat paths and heat capacities cannot become negative. The heat balance is not learned.

**Critical variable.** Of the 28 test cycles that become too hot, 12 exceed only the winding limit, 5 only the magnet limit and 11 both. Thus the winding is the main variable, but the magnets need a check too. The winding limit (120 °C) and the magnet limit (90 °C) are example values, not ratings of this motor.

## Fit and numerics

- The fit simulates each full cycle and compares all four temperatures every 5 s. Each cycle has the same weight, and each run starts from the measured temperatures.
- The solver is explicit (Tsit5), with tolerances of 1e-6. A stiff solver was not necessary.
- The network fit took about 17 hours for the first cycle and 5.5 hours for all five. The formula fit took about 90 seconds for all five.
- No optimizer reported convergence, so we judge a fit by its test score.
- One training cycle was not sufficient. With five, the mean winding error decreased from 4.9 to 2.2 °C (RMS), and the wrong predictions from 7 to 4 of 54.

## What surprised us

**The missed peaks are very short.** Cycles 43, 70 and 80 exceed 120 °C for 55, 8.5 and 17 s. The predicted peaks are 2.5 to 4.1 °C too low. The winding can heat up by more than 15 °C in one minute shortly before the peak. In the fitted formula model, the winding follows the teeth with a time constant of about 50 s at standstill. We suspect two causes, but did not test them:

- One temperature represents the full winding, but a real winding does not heat up evenly.
- The mean error of a full cycle hardly changes when a few seconds are wrong.

**The largest errors occur at high torque and low speed.** Ten test cycles have their peak above 150 Nm and below 1500 rpm. Their mean peak error is 7.7 °C, against 2.0 °C in the other 44. We selected this range after we saw the results. The training data contains only 37 minutes above 150 Nm and below 1100 rpm, in 23 hours.

**Near standstill, the magnet is the weak point.** In cycle 2 (about 100 rpm, 206 Nm), the network model predicts a magnet peak of 93 °C, but the measurement is 46 °C. The formula model is 27 °C too high. Its magnet loss is almost zero at this speed, so its error must come from the heat paths to the magnets. No training cycle holds more than 150 Nm below 200 rpm for more than one minute, so the data hardly determines these paths.

**The networks do not know that no current means no loss.** After 5 hours with the motor off, the network model heats the magnets from 25 to 34 °C. The formula model stays at 25 °C.

**Formulas are as good on this motor.** The formula model predicts 51 of 54 test cycles correctly, and the network model 50. At high torque and low speed, the formulas have about half the peak error (4.1 against 7.7 °C). We expect more benefit from networks where a loss or a heat path has no known formula.

## What did not work

- **More training cycles in general.** Two formula fits with ten cycles had a mean winding peak error of 2.4 °C, against 2.2 °C with five. We did not repeat this with the networks.
- **More time on the same data** is not a likely correction. The peak errors in the training cycles (up to 3.6 °C) are as large as those in the missed cycles.

## Verification

- The split was fixed before the first fit: 5 cycles for training, 10 to select the decision rule, 54 for the test. The test cycles were scored one time.
- 33 of the 54 cycles got a clear answer, and none was wrong. We also tried 60 other settings of the rule, and none gave a wrong clear answer.
- The largest peak errors are 18 °C (winding) and 23 °C (magnet), both too high, and both in cycles at high torque and low speed.
- **Not verified:** calculated currents and voltages as inputs, errors in the starting temperatures, a different coolant flow, and other motors.

## To change the model

- **Limits** can change without a new fit. The allowances (8 °C winding, 5 °C magnet) belong to these fits.
- **Training cycles** matter more than the number of iterations. First compare their torque and speed range with the new cycles.
- **A new motor or cooling system** needs new data and a new fit.

## Next steps

None of these is done.

1. **Train on cycles with high torque at low speed.** This shows whether the correct data removes the largest errors. It needs a new network fit. Rule-selection cycles 2, 36 and 44 contain such data, so the test cycles can stay out of the fit.
2. **Combine formulas and networks.** Use formulas for the copper and magnet losses, and networks only for the heat paths. This shows whether known physics corrects the errors at standstill and with the motor off. It needs one new fit.
3. **Give more weight to the peaks in the fit.** This tests our theory about the short missed peaks. It needs a new error measure and one fit of the formula model, which takes minutes.
4. **Use calculated currents and voltages.** A new duty cycle is usually given as torque and speed. This shows how much accuracy remains. It needs a motor and drive model with data for this motor.
