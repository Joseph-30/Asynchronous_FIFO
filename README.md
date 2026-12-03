# Asynchronous FIFO Physical Design (Sky130)

RTL, timing constraints, RTL-to-GDSII physical design flow, and post-layout verification for a production-hardened, parameterized Asynchronous FIFO based on the Cummings architecture. Implemented using **LibreLane (v3.0.17)** targeting the **SkyWater 130nm (`sky130_fd_sc_hd`)** PDK.

---

## Architecture & RTL Features

- **Cummings Gray-Code CDC:** Safely transfers read/write pointers across independent `wclk` and `rclk` domains using 2-FF synchronizers (`cdc_sync`) with `(* keep_hierarchy *)` and `(* keep = "true" *)` attributes to prevent synthesis optimization across CDC stages.
- **Hardened Reset Handling:** Internal async-assert, sync-deassert reset synchronizers (`rst_sync`) for both clock domains. `wfull` resets to `1'b1` to backpressure upstream producers while in reset.
- **Parameterized & Lint-Clean:** Configurable `DATASIZE` (default `8`) and `ADDRSIZE` (default `4`, depth `16`; supports `ADDRSIZE >= 1` via `generate` guard) with explicit bit-width matching.
- **First-Word Fall-Through (FWFT) Memory:** Dual-port register-file memory (`fifomem`) with combinational read.
- **CDC-Safe Constraints (`async_fifo.sdc`):** Bounds cross-domain datapath skew to `< 1` clock cycle (`set_max_delay 8.0 -ignore_clock_latency` on `10 ns` clocks) with `set_false_path -hold`, `0.75 ns` max transition, and `0.20 pF` max capacitance.

---

## Signoff Results (Sky130A, 100 MHz Dual Clocks)

| Signoff Metric | Result | Details |
| :--- | :--- | :--- |
| **Setup Timing (9 corners)** | **PASS** | `0` violations; worst slack `+2.051 ns` (`max_ss_100C_1v60`) |
| **Hold Timing (9 corners)** | **PASS** | `0` violations; worst slack `+0.077 ns` (`min_ff_n40C_1v95`) |
| **Max Slew / Cap / Fanout** | **PASS** | `0 / 0 / 0` violations across all 9 PVT/RC corners |
| **Worst Clock Skew** | **PASS** | `17.2 ps` (`max_ss_100C_1v60`) |
| **DRC (Route / KLayout / Magic)** | **PASS** | `0 / 0 / 0` errors |
| **LVS (Netgen) & Antenna** | **PASS** | `0` LVS mismatches; `0` antenna nets/pins |
| **Post-Layout GLS (`iverilog`)** | **PASS** | `723` writes, `716` reads verified, `0` errors (unit-delay functional) |
| **Physical Footprint** | **INFO** | `735` stdcells (`172` DFFs), `59.7%` util, `18,418.3 µm²` die area, `13,420 µm` wirelength |

---
### Final GDSII Layout (Sky130A)

![Async FIFO Sky130 GDSII Layout](docs/layout.png)

### Post-Layout Waveforms (GTKWave)

**1. Full/Empty Boundary, Hardened Reset & Overflow Protection (`0–1120 ns`)**  
Shows `wfull` and `rempty` asserting during async reset, clean post-reset `wfull` release, 16-word fill (`00`–`0F`), overflow write rejection (`EE` ignored while `wfull = 1`), and complete 16-word drain.

![Post-Layout GLS Boundary Waveform](docs/gtkwave_boundary.png)

**2. Asynchronous Clock Ratio & Backpressure (`wclk = 50 MHz`, `rclk = 16.7 MHz`)**  
Shows 3:1 mismatched asynchronous clocks, 2-FF `wptr` synchronization latency before `rempty` deassertion, ordered FWFT readout (`81, 63, 8D, 01, 76, 8C, 12, E8`), and `wfull` throttling the faster writer.

![Post-Layout GLS Async Ratio Waveform](docs/gtkwave_async.png)
## File Structure

- `async_fifo.v` — Production-hardened RTL (`async_fifo`, `rst_sync`, `cdc_sync`, `fifomem`, `wptr_full`, `rptr_empty`).
- `async_fifo.sdc` — Dual-clock timing, bounded CDC `set_max_delay`, and slew/capacitance constraints.
- `tb_async_fifo.v` — Self-checking Verilog-2005 testbench with circular-buffer scoreboard (compatible with both RTL and flattened Sky130 gate-level netlists).
- `librelane_flow.ipynb` — Reproducible Google Colab notebook running the full RTL-to-GDSII flow, signoff audit, and post-layout simulation.
- `docs/layout.png` — Final routed and filled Sky130 GDSII layout snapshot from KLayout.
- `docs/gtkwave_boundary.png` — Post-layout GLS GTKWave capture of reset, full/empty boundaries, and overflow protection.
- `docs/gtkwave_async.png` — Post-layout GLS GTKWave capture under 3:1 asynchronous write/read clocks.
---

## RTL-to-GDSII Flow (LibreLane)

1. **Synthesis (`Yosys.Synthesis`):** Maps RTL to `sky130_fd_sc_hd` while preserving `rst_sync` and `cdc_sync` hierarchy.
2. **Floorplan, Tap/Endcap, IO, PDN (`OpenROAD`):** Defines die/core grid, places pins, and builds the VDD/VSS strap network.
3. **Placement & Pre-CTS Repair (`OpenROAD`):** Global placement, legalization, and `RepairDesign` (`DESIGN_REPAIR_MAX_SLEW_PCT=45`).
4. **CTS & Routing (`OpenROAD`):** Dual-domain clock tree synthesis, global routing, `RepairDesignPostGRT`, detailed routing, and decap/filler insertion.
5. **Extraction & 9-Corner STA (`OpenROAD.RCX`, `OpenROAD.STAPostPNR`):** Extracts SPEF parasitics across `min`/`nom`/`max` RC corners and verifies setup, hold, slew, cap, and fanout across `ff`/`tt`/`ss` PVT corners.
6. **Physical Signoff (`KLayout`, `Magic`, `Netgen`):** GDSII streamout, KLayout DRC, Magic DRC, SPICE extraction, and Netgen LVS.

---

## Verification & Post-Layout Simulation

### Prerequisites
- **LibreLane** (runs directly in Google Colab via `librelane_flow.ipynb`)
- **Icarus Verilog (`iverilog`)** & **GTKWave** (optional, for local waveform inspection)

### Running Post-Layout Functional GLS
Timing against extracted SPEF parasitics is signed off statically in OpenSTA across all 9 corners. Functional equivalence of the routed/filled Sky130 gate-level netlist is verified with unit-delay GLS (`-DFUNCTIONAL -DUNIT_DELAY=#1`) across full/empty boundaries, fast-write/slow-read, slow-write/fast-read, near-equal async clocks, and mid-flight async reset recovery:

```bash
# Compile post-layout gate-level simulation
iverilog -g2012 -DFUNCTIONAL -DUNIT_DELAY=#1 -o post_layout_sim.vvp \
  tb_async_fifo.v \
  path/to/async_fifo.nl.v \
  /path/to/sky130A/libs.ref/sky130_fd_sc_hd/verilog/primitives.v \
  /path/to/sky130A/libs.ref/sky130_fd_sc_hd/verilog/sky130_fd_sc_hd.v

# Execute simulation
vvp post_layout_sim.vvp
```
To inspect waveforms locally, add $dumpfile("post_layout_waves.vcd"); $dumpvars(0, tb_async_fifo); to an initial block in tb_async_fifo.v, re-run vvp, and open with:

```Bash
gtkwave post_layout_waves.vcd
```
