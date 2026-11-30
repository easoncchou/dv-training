# msg_queue Verification Plan

DUT: `msg_queue` ([src/rtl/msgq.sv](../src/rtl/msgq.sv)). Design spec: [msgq.md](msgq.md).

## 1. Scope

**In scope**
- AXI4-Lite slave protocol compliance on all five channels
- Message push to RX FIFOs: data integrity and per-FIFO ordering
- SLVERR responses for every error case in the spec
- Status register reads
- Local `rx_*` pop interface, including backpressure
- Reset behavior
- Several parameter configurations (section 7)

**Out of scope**
- `sync_fifo` internals. It is verified on its own; here it is only checked through the msgq's ports.
- The interconnect and address routing between nodes. The TB connects the AXI agent directly to the DUT.
- `*prot` handling. The spec says it is ignored, so it is randomized but not checked.

## 2. Testbench Architecture

```
               +-------------------------- env ---------------------------+
               |                                                          |
  sequences -> | axi_lite_master_agent ──s_*──►  DUT  ──rx_*──► rx_agent[i] |
               |   (driver, monitor)                       (ready driver, |
               |        │                                    monitor)     |
               |        ▼                                       │         |
               |   scoreboard + reference model  ◄──────────────┘         |
               |        │                                                 |
               |   coverage collector         SVA checker (bound to DUT)  |
               +----------------------------------------------------------+
```

| Component | Role |
|---|---|
| AXI4-Lite master agent | Drives writes and reads. Can randomize AW/W ordering and gaps, and B/R ready delays. The monitor publishes completed transactions with their responses. |
| RX agent (one per FIFO) | Drives `rx_ready` with configurable backpressure (always ready, random, long stalls). The monitor publishes each popped word. |
| Reference model | One queue per FIFO, depth `FIFO_DEPTH`. Predicts the response for each write and the value of each status read. |
| Scoreboard | Compares DUT responses, popped data, and status read data against the model. |
| SVA checker | Protocol and structural assertions (section 4), bound into the DUT. |
| Coverage collector | Functional covergroups (section 5). |

### Reference model timing

The model must update at the same points in time as the DUT, or it will predict wrong responses on corner cases:

- **Push** happens at the internal "write fire" point: the cycle where AW and W are both held and B is free. Fullness is judged **at that cycle**. A pop in the same cycle does not free a slot for that write.
- **Status read** samples `count/full/empty` at the AR handshake cycle. A push or pop in that same cycle is not visible in the returned value.

The simplest way to stay accurate is to have the model watch `rx_push`/`rx_valid & rx_ready` and the AR handshake through a small whitebox monitor, instead of inferring timing from the AXI transactions alone.

## 3. Feature List and Checks

| ID | Feature | How it is checked |
|---|---|---|
| F1 | Write to a data slot pushes the word into the matching FIFO | Scoreboard: popped data equals the written data |
| F2 | Each FIFO keeps the order its writes were accepted in | Scoreboard: per-FIFO in-order compare |
| F3 | FIFOs are independent | Scoreboard: no word appears in the wrong FIFO |
| F4 | Write to a full FIFO returns SLVERR and is dropped | Scoreboard: predicted response matches; no extra word pops later |
| F5 | Partial `WSTRB` returns SLVERR and is dropped | Same as F4 |
| F6 | Write to the status region returns SLVERR | Same as F4 |
| F7 | Write to a slot `>= NUM_FIFOS` returns SLVERR | Same as F4 |
| F8 | Status read returns `count`, `full`, `empty` | Scoreboard against the model; upper unused bits are 0 |
| F9 | Read of the data region or an out-of-range slot returns SLVERR with data 0 | Scoreboard |
| F10 | AW and W are accepted in either order or in the same cycle | Coverage plus F1 checks passing |
| F11 | B and R wait for `bready`/`rready` without losing data | SVA stability checks plus scoreboard |
| F12 | `rx_*` pop interface follows valid/ready rules | SVA |
| F13 | Byte-offset address bits are ignored | Scoreboard on unaligned addresses |
| F14 | Reset clears all FIFOs and AXI state | Directed test plus SVA on reset values |
| F15 | Push and pop on the same FIFO in the same cycle | Coverage plus scoreboard |

## 4. Assertions (SVA)

**AXI4-Lite slave outputs**
- `s_bvalid` stays high until `s_bready`; `s_bresp` is stable while `s_bvalid && !s_bready`.
- `s_rvalid` stays high until `s_rready`; `s_rdata` and `s_rresp` are stable while waiting.
- `s_bresp` and `s_rresp` are only OKAY (`2'b00`) or SLVERR (`2'b10`).
- `s_bvalid` only rises after an AW handshake and a W handshake for that write have both happened.
- Number of B responses never exceeds the number of completed AW/W pairs (no spurious B).

**AXI4-Lite master inputs (assumptions; used as checks on the agent)**
- `s_awvalid`, `s_wvalid`, `s_arvalid` stay high until accepted, with stable payloads.

**Internal / structural**
- No push into a FIFO that is full.
- `rx_count[i] <= FIFO_DEPTH`.
- `rx_valid[i] == !empty` and `full` iff `count == FIFO_DEPTH`.
- `rx_data[i]` is stable while `rx_valid[i] && !rx_ready[i]`.
- At most one bit of `rx_push` is set in any cycle.

**Reset**
- During and right after reset: `s_bvalid`, `s_rvalid`, and all `rx_valid` are 0, and all `rx_count` are 0.

## 5. Functional Coverage

| Covergroup | Coverpoints / crosses |
|---|---|
| `cg_write` | target FIFO index × response; region (data, status) × in-range / out-of-range; WSTRB (all ones, all zeros, partial) |
| `cg_write_order` | AW before W, W before AW, same cycle; gap length between them (0, 1, 2–5, >5) |
| `cg_read` | status slot index × FIFO state (empty, partial, full); data-region read; out-of-range read |
| `cg_fifo_level` | per FIFO: count reaches 0, 1, `DEPTH-1`, `DEPTH`; transitions full→not full and empty→not empty |
| `cg_corner` | write fires while target is full and being popped the same cycle; status read in the same cycle as a push or pop; push and pop together at count 0 and at `DEPTH` |
| `cg_backpressure` | `bready` delay (0, 1, 2–5, >5); `rready` delay buckets; `rx_ready` low for long stalls |
| `cg_reset` | reset asserted while idle, with a write held, with B pending, with R pending |

## 6. Test List

| Test | Purpose | Features |
|---|---|---|
| `smoke_test` | One write and one pop per FIFO; one status read each | F1, F8 |
| `fill_drain_test` | Fill each FIFO to full, overflow by one, drain, read status at each step | F2, F4, F8 |
| `error_resp_test` | Directed: partial WSTRB, status-region write, data-region read, out-of-range slot | F5–F7, F9 |
| `aw_w_order_test` | All three AW/W orderings with varied gaps | F10 |
| `backpressure_test` | Slow `bready`, `rready`, and `rx_ready` | F11, F12 |
| `unaligned_addr_test` | Writes and reads with nonzero byte-offset bits | F13 |
| `reset_test` | Reset in each `cg_reset` state, then a smoke sequence | F14 |
| `concurrent_test` | Writes and status reads while consumers pop at random | F3, F8, F15 |
| `random_test` | Constrained-random mix of all of the above, many seeds | All |

## 7. Parameter Configurations

| Config | `NUM_FIFOS` | `FIFO_DEPTH` | `DATA_W` | `NODE_ADDR_BITS` | Why |
|---|---|---|---|---|---|
| default | 4 | 16 | 32 | 12 | Baseline |
| tiny | 1 | 2 | 32 | 12 | Full/empty edges every few writes |
| wide | 4 | 16 | 64 | 12 | 8-byte slot stride, upper status bits |
| min_window | 4 | 4 | 32 | 5 | Smallest legal window; region bit at bit 4 |
| many | 32 | 8 | 32 | 12 | Larger slot index range |

## 8. Exit Criteria

- All tests pass in every configuration, with `random_test` passing on at least 100 seeds per config.
- 100% functional coverage, or every hole explained and waived.
- 100% line and branch code coverage on `msgq.sv`, with any exclusions explained.
- No assertion failures; every SVA has at least one non-vacuous pass.
- Every bug found has a test that reproduces it.

## 9. Open Questions

- What should happen on a `*prot` mismatch? Currently ignored. Confirm with the designer.
- Should unaligned addresses return SLVERR instead of being accepted?
- With 64-bit data, should status bits 63:32 stay reserved as 0?
