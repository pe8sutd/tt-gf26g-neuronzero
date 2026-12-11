# NeuronZero on silicon: companion app

A single-file web app for this chip, in the style of the original
[NeuronZero site](https://neuronzero.vercel.app/). Open `index.html` in any
browser (no build step, no server).

- **Try the neuron**: toggle the nine inputs, load any digit program
  (3x3 pixels or nine features), watch z, MATCH and all 512 inputs.
- **Lab**: draw a digit and run SCAN, 3x3 or FEAT. Feature extraction and
  programs are ported from NeuronZero's `web/lib` and `cyd/include`.
- **Chip**: block diagram, live MCP23017 / MCP4461 registers, and the
  12-clock accumulator stepped one clock at a time.
- **I2C bus**: every transaction byte by byte with ACK/NACK, `board.h`
  presets, a free-form command line and an Arduino sketch for the CYD.

Every control drives a JavaScript model of the taped-out RTL (1x1 build:
MCP4461 increment/decrement are ACKed and ignored) through the same I2C
transactions the ESP32 sends. It is a simulation, not a link to silicon.
