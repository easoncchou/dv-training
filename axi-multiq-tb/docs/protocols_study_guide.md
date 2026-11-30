# Hardware Protocols for DV Interviews: Study Guide

The guide has six parts:
1. Valid/ready handshake
2. AMBA (APB, AHB, AXI4)
3. Async FIFO and clock-domain crossing (CDC)
4. PCIe
5. Ethernet
6. The verification angle, with code

Each protocol part ends with what to remember for interviews. Part 6 shows how you'd verify these protocols.

---

## Part 1: Valid/ready handshake

### The rules
```
clk      _|‾|_|‾|_|‾|_|‾|_|‾|_|‾|_
valid    ____|‾‾‾‾‾‾‾‾‾‾‾‾|________
ready    ________|‾‾‾‾|‾‾‾‾‾‾‾‾‾‾‾
data     ----< D0         >-------
                      ^ transfer happens here (valid && ready at the edge)
```
1. A transfer happens on a rising clock edge where `valid && ready` is true.
2. Once the source raises `valid`, it must keep `valid` high and the data unchanged until the transfer happens.
3. **`valid` must not depend on `ready`.** If the source waits for `ready` and the sink waits for `valid`, neither moves and the link deadlocks.
4. `ready` may depend on `valid`. The sink may also raise `ready` before `valid` arrives, and may drop it again before `valid` arrives.
5. With both signals held high, one transfer happens every cycle. That is full throughput.

### The skid buffer (a very common interview question)
**The problem:**
- Long pipelines need `ready` to come out of a flip-flop. A combinational path from `m_ready` back to `s_ready` across many stages fails timing.
- A registered `ready` arrives one cycle late.
- So the upstream side may send one more beat after the downstream side has stalled. That beat needs a place to go.

**The fix:** a two-entry buffer: the output register plus one extra "skid" register.

```systemverilog
module skid_buffer #(parameter W = 32) (
  input  logic         clk, rst_n,
  input  logic         s_valid,  input  logic [W-1:0] s_data,  output logic s_ready,
  output logic         m_valid,  output logic [W-1:0] m_data,  input  logic m_ready
);
  logic         skid_valid;
  logic [W-1:0] skid_data;

  assign s_ready = !skid_valid;          // driven from a flop: no comb path from m_ready

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_valid    <= 1'b0;
      skid_valid <= 1'b0;
    end else if (m_ready || !m_valid) begin  // the output register can accept a new beat
      if (skid_valid) begin                  // drain the parked beat first
        m_valid    <= 1'b1;
        m_data     <= skid_data;
        skid_valid <= 1'b0;
      end else begin                         // pass the input straight through
        m_valid    <= s_valid;
        m_data     <= s_data;
      end
    end else if (s_valid && s_ready) begin   // output stalled: park the incoming beat
      skid_valid <= 1'b1;
      skid_data  <= s_data;
    end
  end
endmodule
```

**Interview points:**
- This keeps full throughput and still breaks the combinational path on `ready`.
- Inserting a plain register into the data path costs nothing extra.
- Inserting a plain register into the `ready` path makes you lose beats, unless you add a skid buffer.

---

## Part 2: AMBA

### APB: simple 2-phase register bus
```
pclk     _|‾|_|‾|_|‾|_|‾|_|‾|_
psel     ___|‾‾‾‾‾‾‾‾‾‾‾‾|____
penable  _______|‾‾‾‾‾‾‾‾|____
pready   ___________|‾‾‾‾|____
paddr    ---<   A        >----
            SETUP ACCESS(wait) ACCESS(done)
```
- **Setup phase (1 cycle):** `PSEL=1`, `PENABLE=0`. Address, `PWRITE` and `PWDATA` are valid.
- **Access phase:** `PENABLE=1`.
  - All signals stay stable until `PREADY=1`.
  - The transfer completes on the edge where `PSEL && PENABLE && PREADY`.
- **After the transfer:** `PENABLE` drops. Either the bus goes idle, or the next setup phase starts (`PSEL` stays high).
- **Version differences:**
  - APB3 added `PREADY` and `PSLVERR`.
  - APB4 added `PSTRB` (byte strobes) and `PPROT`.
- **Throughput:** every transfer takes at least 2 cycles, and there is no pipelining. That's acceptable for register access.

### AHB: pipelined address and data phases
- The address phase of transfer N+1 overlaps the data phase of transfer N.
- **HTRANS:**
  - `IDLE`: no transfer.
  - `BUSY`: the master pauses in the middle of a burst.
  - `NONSEQ`: first beat, or a single transfer.
  - `SEQ`: following beats of a burst.
- **HBURST:** `SINGLE`, `INCR`, `WRAP4/8/16`, `INCR4/8/16`. A burst must not cross a 1 KB boundary.
- **Wait states:** `HREADY=0` stretches the current data phase. That also holds the next address phase in place.
- **Errors:** an ERROR response takes 2 cycles. The first cycle gives the master time to cancel the next transfer, which is already in its address phase.

### AXI4: the main event
**Five independent channels, each with its own valid/ready handshake:**

| Channel | Direction | Key signals |
|---|---|---|
| AW (write address) | M→S | AWID, AWADDR, AWLEN, AWSIZE, AWBURST |
| W (write data) | M→S | WDATA, WSTRB, WLAST (no WID in AXI4) |
| B (write response) | S→M | BID, BRESP |
| AR (read address) | M→S | ARID, ARADDR, ARLEN, ARSIZE, ARBURST |
| R (read data) | S→M | RID, RDATA, RRESP, RLAST |

**Burst encoding:**
- `AxLEN` is the number of beats minus 1.
  - INCR bursts: up to 256 beats.
  - FIXED and WRAP bursts: up to 16 beats.
- Bytes per beat = 2^AxSIZE.
- AxBURST: `00` = FIXED (same address every beat, e.g. a FIFO port), `01` = INCR, `10` = WRAP, `11` = reserved.

**Address calculation (practice until it's automatic):**
- **INCR:** the first beat may be unaligned. Every later beat goes to `aligned_start + n × size`.
- **WRAP:**
  - The start address must be aligned to the beat size, and the length must be 2, 4, 8 or 16.
  - `total = size × beats`.
  - `wrap_boundary = floor(start / total) × total`.
  - Example: start `0x34`, size 4 bytes, 4 beats. Total is 16 bytes, so the boundary is `0x30`. The beats go to `0x34, 0x38, 0x3C, 0x30`.
  - Why WRAP exists: cache-line fills that fetch the critical word first.
- **The 4 KB rule:** a burst may not cross a 4 KB page boundary. The reason is that slaves are decoded on 4 KB granularity, so one burst must never span two slaves.

**Handshake dependency rules (they prevent deadlock):**
- The master must **not** wait for AWREADY or WREADY before asserting AWVALID or WVALID.
- The slave **may** wait for AWVALID, WVALID or both before asserting AWREADY or WREADY.
- The slave must wait for **both** of these before asserting BVALID:
  - the AW handshake, and
  - the W handshake on the beat with WLAST.
- The slave must wait for the AR handshake before asserting RVALID.
- Consequence: **write data can arrive before the write address.** Your BFM (bus functional model, the driver/model that speaks the protocol) and scoreboard must handle that case.

**Ordering by ID:**
- Responses with the same ID return in order.
- Responses with different IDs may return out of order. This lets a fast slave's data overtake a slow slave's.
- AXI4 removed write-data interleaving: W beats arrive in the same order as the AW addresses.
- Read data with different IDs *may* interleave on the R channel.

**Other signals:**
- **WSTRB:** one bit per byte lane, enabling that byte.
  - In a narrow transfer (AxSIZE smaller than the bus width), the active lanes move across the bus as the address increments.
- **Responses:** `OKAY`, `EXOKAY` (exclusive access succeeded), `SLVERR` (slave error), `DECERR` (decode error: no slave at that address).
  - An error does **not** cut a burst short. Every beat is still transferred.
- **Rarely asked:** `AxLOCK` (exclusive access), `AxCACHE`, `AxPROT`, `AxQOS`.

**Variants:**
- **AXI-Lite:**
  - One beat per transaction and no IDs.
  - Every transfer uses the full data width.
  - Used for register access.
- **AXI-Stream:**
  - No addresses, just a stream of beats.
  - Signals: TVALID, TREADY, TDATA, TSTRB, TKEEP, TLAST (end of packet), TID, TDEST, TUSER.

**Interview points:**
- Why separate channels: reads and writes run in parallel, and many transactions can be outstanding at once, which hides latency.
- Why IDs: they allow out-of-order completion.
- Why the 4 KB rule: address decoding granularity.
- Expect to compute a WRAP sequence on the whiteboard.

---

## Part 3: Async FIFO and CDC

### CDC basics
- **Metastability:** a flop samples an input that changed too close to the clock edge and settles slowly to an unpredictable value. A 2-flop synchronizer gives it a full cycle to settle. Adding a 3rd flop raises MTBF (mean time between failures) further.
- **Which synchronizer for which signal:**

  | What's crossing | Technique |
  |---|---|
  | 1-bit level | 2-flop synchronizer |
  | 1-bit pulse | Toggle synchronizer: convert the pulse to a toggle, sync it, then XOR-detect the edge. A short pulse from a fast domain would otherwise be missed. |
  | Multi-bit bus | Gray code (counters only), a req/ack handshake, or an async FIFO |

- **Never put independent 2-flop synchronizers on each bit of a binary bus.** Each bit can resolve on a different cycle, so the receiver can see a value that never existed.
- **Reconvergence:** two signals synchronized separately and then combined can be skewed by one cycle relative to each other.

### Why Gray-code pointers work
- Only 1 bit changes per increment.
- If that bit goes metastable, the synchronizer settles to either the old value or the new one. Both are valid pointer values.
- So the far side is at worst conservative: it reports "still full" or "still empty" one or two cycles longer than necessary. It is never wrong in the unsafe direction.
- Binary to Gray conversion: `g = b ^ (b >> 1)`.

### Async FIFO RTL
This is the Cummings-style design. You should be able to derive it from scratch.
```systemverilog
module async_fifo #(parameter W = 8, A = 4) (  // depth = 2**A
  input  logic wclk, wrst_n, winc,  input  logic [W-1:0] wdata, output logic wfull,
  input  logic rclk, rrst_n, rinc,  output logic [W-1:0] rdata, output logic rempty
);
  logic [W-1:0] mem [2**A];
  logic [A:0] wbin, wgray, wbin_nxt, wgray_nxt;     // A+1 bits: the extra MSB
  logic [A:0] rbin, rgray, rbin_nxt, rgray_nxt;     //   tells full apart from empty
  logic [A:0] wq1_rgray, wq2_rgray, rq1_wgray, rq2_wgray;

  // ---------------- write domain ----------------
  assign wbin_nxt  = wbin + (winc & ~wfull);
  assign wgray_nxt = (wbin_nxt >> 1) ^ wbin_nxt;
  always_ff @(posedge wclk or negedge wrst_n)
    if (!wrst_n) {wbin, wgray, wfull} <= '0;
    else begin
      wbin  <= wbin_nxt;
      wgray <= wgray_nxt;
      // full: pointers wrapped once more -> in Gray, the top 2 bits differ, the rest match
      wfull <= (wgray_nxt == {~wq2_rgray[A:A-1], wq2_rgray[A-2:0]});
    end
  always_ff @(posedge wclk) if (winc && !wfull) mem[wbin[A-1:0]] <= wdata;
  always_ff @(posedge wclk or negedge wrst_n)            // sync rptr -> wclk
    if (!wrst_n) {wq2_rgray, wq1_rgray} <= '0;
    else         {wq2_rgray, wq1_rgray} <= {wq1_rgray, rgray};

  // ---------------- read domain -----------------
  assign rbin_nxt  = rbin + (rinc & ~rempty);
  assign rgray_nxt = (rbin_nxt >> 1) ^ rbin_nxt;
  always_ff @(posedge rclk or negedge rrst_n)
    if (!rrst_n) begin {rbin, rgray} <= '0; rempty <= 1'b1; end
    else begin
      rbin   <= rbin_nxt;
      rgray  <= rgray_nxt;
      rempty <= (rgray_nxt == rq2_wgray);                // empty: pointers identical
    end
  assign rdata = mem[rbin[A-1:0]];
  always_ff @(posedge rclk or negedge rrst_n)            // sync wptr -> rclk
    if (!rrst_n) {rq2_wgray, rq1_wgray} <= '0;
    else         {rq2_wgray, rq1_wgray} <= {rq1_wgray, wgray};
endmodule
```
**Why full inverts the top 2 bits:**
- When the FIFO is full, the write pointer has wrapped once more than the read pointer.
- In binary that means only the MSB differs.
- Gray code is a reflected code: after the wrap, the lower half of the sequence is mirrored. So in Gray, the second-highest bit is inverted as well.

### FIFO depth calculation (asked often)
**Question:** writes arrive at 100 MHz in a back-to-back burst of 120 words. Reads run continuously at 50 MHz. What is the minimum depth?

- Time to write the burst: 120 / 100 MHz = 1.2 µs.
- Words read during that time: 1.2 µs × 50 MHz = 60.
- **Minimum depth: 120 − 60 = 60.**
- Then add margin for synchronizer latency (about 2–3 cycles in each domain).

**Variants you may get:**
- Duty cycles, such as "the writer is active 1 cycle in 2" or "the reader has 3 idle cycles every 4". Convert each side to an effective rate first.
- "What's the worst case for back-to-back bursts?" The worst case is two bursts at the boundary between two frames, i.e. 2 × burst length written as one continuous burst.

---

## Part 4: PCIe (interview-level depth)

### Architecture
- **Topology:**
  - Root Complex (connects the CPU and memory), switches, and endpoints.
  - Point-to-point serial links. There is no shared bus.
- **Lanes:** x1, x2, x4, x8 or x16. Each lane is one transmit and one receive differential pair, so the link is full duplex.
- **Speeds:**

  | Gen | Rate | Encoding |
  |---|---|---|
  | 1 | 2.5 GT/s | 8b/10b (20% overhead) |
  | 2 | 5 GT/s | 8b/10b |
  | 3 | 8 GT/s | 128b/130b (~1.5% overhead) |
  | 4 | 16 GT/s | 128b/130b |
  | 5 | 32 GT/s | 128b/130b |
  | 6 | 64 GT/s | PAM4 signalling, FLIT mode with FEC |

  - Rule of thumb: Gen3 x1 ≈ 1 GB/s per direction.

### Three layers
| Layer | Unit | Job |
|---|---|---|
| Transaction | TLP (Transaction Layer Packet) | Reads, writes, completions, messages; flow-control credits; ordering |
| Data Link | DLLP (Data Link Layer Packet) | Reliable delivery: sequence numbers, 32-bit LCRC, Ack/Nak, replay buffer; carries flow-control updates |
| Physical | Symbols / blocks | Encoding, scrambling, lane deskew, link training (LTSSM) |

### TLP types
| Category | TLPs | Gets a completion? |
|---|---|---|
| **Posted** | Memory Write (MWr), Message | No (fire and forget) |
| **Non-posted** | Memory Read (MRd), IO read/write, Config read/write (CfgRd/CfgWr) | Yes |
| **Completion** | Cpl (no data), CplD (with data) | — |

### TLP header fields
- **Header size:** 3 DW (DW = 4-byte doubleword) for 32-bit addresses, 4 DW for 64-bit addresses.
- **Fmt:** header size, and whether the TLP carries data.
- **Type:** MRd, MWr, Cpl, and so on.
- **TC:** traffic class.
- **Attr:** Relaxed Ordering, No Snoop, ID-based Ordering.
- **TD:** an ECRC digest is present. **EP:** the TLP is poisoned.
- **Length:** payload size in DW, 10 bits wide (0 means 1024).
- **Requester ID:** Bus[8]:Device[5]:Function[3], called the BDF.
- **Tag:** 8 bits, or 10 bits in Gen4+. It matches a completion to its request.
- **First DW BE / Last DW BE:** byte enables for the first and last DW of the payload.
- **Completion-only fields:**
  - Completer ID.
  - Status: SC = success, UR = Unsupported Request, CA = Completer Abort, CRS = Configuration Request Retry Status.
  - Byte Count: bytes remaining in the request.
  - Lower Address.

### Size rules (good assertion and scoreboard material)
- A request must not cross a 4 KB boundary. Same rule as AXI.
- A Memory Write payload must be ≤ MPS (Max Payload Size).
- A Memory Read request must be ≤ MRRS (Max Read Request Size).
- A read may be answered by **several completions**:
  - Each one is ≤ MPS.
  - They are split on RCB (Read Completion Boundary, 64 or 128 bytes) boundaries.
  - The requester reassembles them using Tag + Byte Count + Lower Address.

### Flow control (credits)
- The receiver advertises buffer space as credits, in 6 pools:
  - Posted: PH (header), PD (data)
  - Non-posted: NPH, NPD
  - Completion: CplH, CplD
- 1 header credit = 1 TLP header. 1 data credit = 16 bytes.
- The transmitter may send a TLP only if it has enough credits in the right pools.
  - The counters are modular, so the check uses a modulo comparison.
- The receiver returns credits with UpdateFC DLLPs as its buffers drain.
- Endpoints typically advertise **infinite** completion credits. They only issue reads they already have buffer room to receive.

### Data Link reliability
- Each TLP gets a 12-bit sequence number and a 32-bit LCRC.
- The transmitter keeps each TLP in a **replay buffer** until the receiver Acks it.
- A Nak, or the replay timer expiring, triggers a retransmit from the failed TLP onward.
- After 4 failed replays (REPLAY_NUM rolls over), the link retrains through the LTSSM's Recovery state.

### Ordering (simplified)
- Posted writes must not pass earlier posted writes, unless Relaxed Ordering is set.
- Reads and completions must not pass earlier posted writes. This is the producer-consumer guarantee: a device writes data and then a flag, so a read of the flag implies the data is visible.
- Posted writes **must be allowed** to pass non-posted requests and completions. Otherwise the link can deadlock.

### LTSSM (link training state machine)
- Normal path: **Detect** (is a receiver connected?) → **Polling** (bit lock and symbol lock using TS1/TS2 ordered sets) → **Configuration** (link width, lane numbers) → **L0** (normal operation).
- **Recovery:** used for speed changes, retraining and error recovery.
- **Low-power states:** L0s, L1, L2.
- **Other states:** Hot Reset, Disabled, Loopback.

### Enumeration
- Software scans the hierarchy with configuration TLPs:
  - Type 0 targets a device on the local bus.
  - Type 1 is forwarded through bridges.
- **BAR sizing** (BAR = Base Address Register):
  1. Write all 1s to the BAR.
  2. Read it back.
  3. Mask off the flag bits, invert, add 1. The result is the size.
- **Interrupts:** MSI and MSI-X interrupts are just memory writes to a special address.

### Interview points
- Posted vs non-posted, and why the distinction exists.
- How a 512-byte read gets split into completions.
- How credits prevent overflow.
- What Ack/Nak and replay do.
- What you'd verify: covered in Part 6.

---

## Part 5: Ethernet (interview-level depth)

### Layers
- **MAC:** builds frames, generates and checks the FCS, handles pause frames.
- **PHY:** PCS, PMA and PMD sublayers. Line coding is 8b/10b for 1G and 64b/66b for 10G and above.
- **MAC↔PHY interfaces:** MII, GMII, RGMII, SGMII, XGMII.
- **Client side:** the user logic usually talks to the MAC over AXI-Stream.

### Frame format
```
| Preamble 7B | SFD 1B | Dest MAC 6B | Src MAC 6B | [802.1Q tag 4B] | EtherType/Len 2B | Payload 46–1500B | FCS 4B | IFG ≥12B |
   0x55 x7      0xD5                                 TPID=0x8100                                              CRC-32
                                                     PCP(3) DEI(1) VID(12)
```
- **Frame size** (counted from DA through FCS):
  - Minimum 64 bytes. Payloads shorter than 46 bytes are padded.
  - Maximum 1518 bytes, or 1522 with a VLAN tag.
  - Jumbo frames go up to about 9000 bytes.
  - The 64-byte minimum comes from half-duplex collision detection: a frame had to last at least one round-trip time on the wire.
- **EtherType/Length field:**
  - Value ≥ 0x0600 means EtherType: 0x0800 = IPv4, 0x86DD = IPv6, 0x0806 = ARP, 0x8100 = VLAN tag, 0x8808 = MAC control (pause).
  - Value ≤ 1500 means it's a length field.
- **Addresses:**
  - Multicast: the LSB of the first octet is 1.
  - Broadcast: FF:FF:FF:FF:FF:FF.
- **FCS:** CRC-32 with polynomial 0x04C11DB7, in reflected form. It covers DA through the end of the payload.
- **Pause frames (802.3x):**
  - Sent to 01-80-C2-00-00-01 with EtherType 0x8808 and opcode 0x0001.
  - They carry a pause time in quanta of 512 bit times.
  - PFC (802.1Qbb) does the same thing per priority class.

### Classic line-rate question
**"What is the maximum packet rate on 10G Ethernet?"**
- A minimum frame takes 64 + 8 (preamble + SFD) + 12 (IFG) = **84 bytes = 672 bits** on the wire.
- 10 Gb/s ÷ 672 bits = **14.88 Mpps**.
- At 1G the answer is 1.488 Mpps, which is 672 ns per frame.

### Error types
- **Runt:** shorter than 64 bytes.
- **Oversize (giant):** longer than the maximum frame size.
- **FCS error:** CRC mismatch.
- **Alignment error:** not a whole number of bytes.
- **Underrun:** the transmit FIFO ran dry in the middle of a frame.

---

## Part 6: The verification angle, with examples

### 6.1 UVM agent for a valid/ready stream (the skeleton for everything)
**Sequence item: randomize both the data and the timing**
```systemverilog
class stream_item extends uvm_sequence_item;
  rand bit [31:0]   data;
  rand int unsigned gap;                                   // idle cycles before this beat
  constraint c_gap { gap dist {0 := 70, [1:3] := 25, [4:20] := 5}; }
  `uvm_object_utils(stream_item)
  function new(string name = "stream_item"); super.new(name); endfunction
endclass
```
**Driver: obey the protocol by holding valid until the handshake**
```systemverilog
task run_phase(uvm_phase phase);
  vif.valid <= 0;
  forever begin
    seq_item_port.get_next_item(req);
    repeat (req.gap) @(posedge vif.clk);
    vif.valid <= 1;
    vif.data  <= req.data;
    do @(posedge vif.clk); while (!vif.ready);            // hold until valid && ready
    vif.valid <= 0;                                         // with gap==0 the next item re-asserts
    seq_item_port.item_done();                              //   valid in the same timestep -> back-to-back
  end
endtask
```
**Monitor: passive, records a transaction only on a handshake**
```systemverilog
task run_phase(uvm_phase phase);
  forever begin
    @(posedge vif.clk);                                     // in practice use a clocking block to avoid races
    if (vif.rst_n && vif.valid && vif.ready) begin
      stream_item t = stream_item::type_id::create("t");
      t.data = vif.data;
      ap.write(t);
    end
  end
endtask
```
**Scoreboard: in-order compare (e.g. for a FIFO DUT)**
```systemverilog
`uvm_analysis_imp_decl(_in)
`uvm_analysis_imp_decl(_out)
class fifo_sb extends uvm_scoreboard;
  `uvm_component_utils(fifo_sb)
  uvm_analysis_imp_in  #(stream_item, fifo_sb) in_imp;
  uvm_analysis_imp_out #(stream_item, fifo_sb) out_imp;
  bit [31:0] expected[$];

  function new(string name, uvm_component parent);
    super.new(name, parent);
    in_imp = new("in_imp", this);  out_imp = new("out_imp", this);
  endfunction

  function void write_in(stream_item t);  expected.push_back(t.data);  endfunction

  function void write_out(stream_item t);
    bit [31:0] exp;
    if (expected.size() == 0) begin `uvm_error("SB", "Output with nothing expected") return; end
    exp = expected.pop_front();
    if (t.data !== exp) `uvm_error("SB", $sformatf("Mismatch exp=%h got=%h", exp, t.data))
  endfunction

  function void check_phase(uvm_phase phase);              // catch dropped data at end of test
    if (expected.size()) `uvm_error("SB", $sformatf("%0d items never came out", expected.size()))
  endfunction
endclass
```
**How this extends to other protocols:**
- **AXI, out of order across IDs:** key the expected queues by ID, e.g. `bit [31:0] exp_q[int][$];`. Compare in order *within* each ID only.
- **PCIe completions:** key by Tag instead of ID.
- **A sink that applies backpressure:** a slave-side responder drives `ready` randomly. Constrain it the same way as `gap`.

### 6.2 Assertions (SVA) by protocol

**Valid/ready and AXI handshakes**
```systemverilog
// Payload stable while waiting (write one per channel: AW, W, B, AR, R)
a_aw_stable: assert property (@(posedge aclk) disable iff (!aresetn)
  awvalid && !awready |=> awvalid && $stable({awaddr, awlen, awsize, awburst, awid}));

// No X on control or payload while valid is high
a_aw_no_x: assert property (@(posedge aclk) disable iff (!aresetn)
  awvalid |-> !$isunknown({awaddr, awlen, awsize, awburst, awid}));

// WRAP length must be 2, 4, 8 or 16 beats
a_wrap_len: assert property (@(posedge aclk) disable iff (!aresetn)
  awvalid && awburst == 2'b10 |-> awlen inside {1, 3, 7, 15});

// Reserved burst type is never used
a_no_rsvd_burst: assert property (@(posedge aclk) disable iff (!aresetn)
  awvalid |-> awburst != 2'b11);
```
**The 4 KB rule, using a helper function**
```systemverilog
function automatic bit crosses_4k(logic [31:0] addr, logic [7:0] len, logic [2:0] size);
  logic [31:0] start = (addr >> size) << size;              // align to beat size
  logic [31:0] last  = start + ((len + 1) << size) - 1;     // last byte touched
  return start[31:12] != last[31:12];
endfunction

a_4kb: assert property (@(posedge aclk) disable iff (!aresetn)
  awvalid && awburst == 2'b01 |-> !crosses_4k(awaddr, awlen, awsize));
```
**WLAST on the correct beat: needs auxiliary modelling code**

Real checkers need helper code to track state, as here. Interviewers like candidates who know this.
```systemverilog
// Simplified: assumes AW arrives no later than the W beats (a full checker must handle W-before-AW)
logic [7:0]  len_q[$];
int unsigned beat_cnt;
always @(posedge aclk) begin
  if (!aresetn) begin len_q.delete(); beat_cnt = 0; end
  else begin
    if (awvalid && awready) len_q.push_back(awlen);
    if (wvalid && wready) begin
      if (len_q.size() == 0) $error("W beat with no outstanding AW (or W-before-AW case)");
      else if (wlast != (beat_cnt == len_q[0])) $error("WLAST on wrong beat");
      if (wlast) begin void'(len_q.pop_front()); beat_cnt = 0; end
      else beat_cnt++;
    end
  end
end
```
**APB**
```systemverilog
a_setup_to_access: assert property (@(posedge pclk) disable iff (!presetn)
  psel && !penable |=> psel && penable);                   // a setup phase is always followed by access
a_enable_needs_sel: assert property (@(posedge pclk) disable iff (!presetn)
  penable |-> psel);
a_stable_in_access: assert property (@(posedge pclk) disable iff (!presetn)
  psel && penable && !pready |=> $stable({paddr, pwrite, pwdata, psel, penable}));
a_enable_drops: assert property (@(posedge pclk) disable iff (!presetn)
  psel && penable && pready |=> !penable);
```
**Async FIFO**
```systemverilog
// Gray pointer changes at most one bit per cycle -- check in the SOURCE domain.
// Don't check the synchronized copy: if wclk is faster than rclk it can legally jump several steps.
a_wgray_1bit: assert property (@(posedge wclk) disable iff (!wrst_n)
  $onehot0(wgray ^ $past(wgray)));
a_no_write_when_full: assert property (@(posedge wclk) disable iff (!wrst_n)
  wfull && winc |=> $stable(wbin));
a_no_read_when_empty: assert property (@(posedge rclk) disable iff (!rrst_n)
  rempty && rinc |=> $stable(rbin));
```
The comment on `a_wgray_1bit` is a subtle point that interviewers love: the synchronized pointer may skip Gray-code steps when the write clock is faster, and that is still correct.

### 6.3 Functional coverage
**AXI write bursts**
```systemverilog
covergroup cg_aw @(posedge aclk iff (aresetn && awvalid && awready));
  cp_burst: coverpoint awburst { bins fixed = {0}; bins incr = {1}; bins wrap = {2}; }
  cp_len: coverpoint awlen {
    bins one = {0};  bins two = {1};  bins four = {3};  bins eight = {7};  bins sixteen = {15};
    bins other_le16 = {2, [4:6], [8:14]};
    bins long = {[16:254]};  bins max = {255};
  }
  cp_size:  coverpoint awsize { bins sz[] = {[0:$clog2(DATA_BYTES)]}; }
  cp_align: coverpoint awaddr[$clog2(DATA_BYTES)-1:0] { bins aligned = {0}; bins unaligned = default; }
  x_burst_len: cross cp_burst, cp_len {
    ignore_bins wrap_illegal = binsof(cp_burst.wrap)  && binsof(cp_len) intersect {0, 2, [4:6], [8:14], [16:255]};
    ignore_bins fixed_long   = binsof(cp_burst.fixed) && binsof(cp_len) intersect {[16:255]};
  }
  x_burst_size: cross cp_burst, cp_size;
endgroup
```
**Timing and traffic shape: protocol bugs live here, not in the data values**
```systemverilog
c_long_stall:   cover property (@(posedge aclk) awvalid && !awready [*8:$] ##1 awready);
c_b2b_beats:    cover property (@(posedge aclk) (wvalid && wready) [*16]);      // full throughput
c_ready_first:  cover property (@(posedge aclk) !wvalid && wready ##1 wvalid);  // ready before valid
c_same_cycle:   cover property (@(posedge aclk) awvalid && awready && wvalid && wready && wlast);
```
**Further coverage points:**
- AXI:
  - Outstanding-transaction counter, with bins at 0, 1, mid and max.
  - ID reuse while a transaction with that ID is still outstanding.
  - Out-of-order responses actually observed.
  - Each response type, crossed with read vs write.
  - Write data arriving before the write address.
- FIFO: the full level, the empty level, and writing and reading at the same moment as full or empty asserts.
- Ethernet, frame length bins:
  - Boundaries: 64, 65, 1518, 1519 (oversize), jumbo, plus runts.
  - Also VLAN tagged vs untagged, unicast/multicast/broadcast, pause frames, FCS errors.
- PCIe:
  - Each TLP type × each payload size, including MPS, MPS+1 and 4 KB edges.
  - Split completions.
  - Each completion status.
  - Credit levels at 0, low and infinite.
  - Every LTSSM transition, speed changes.
  - Each error injection type.

### 6.4 Example checkers for PCIe and Ethernet
**Ethernet FCS reference model** (used in the scoreboard to check what the MAC transmits)
```systemverilog
function automatic bit [31:0] eth_crc32(byte unsigned data[$]);   // data = DA .. end of payload
  bit [31:0] crc = 32'hFFFF_FFFF;
  foreach (data[i]) begin
    crc ^= data[i];
    repeat (8) crc = crc[0] ? (crc >> 1) ^ 32'hEDB8_8320 : (crc >> 1);  // reflected poly
  end
  return ~crc;                                                    // sent LSB byte first
endfunction
```
**Ethernet scoreboard checks:**
- The payload matches.
- The pad was added when the payload was shorter than 46 bytes.
- The FCS is correct.
- IFG ≥ 12 bytes between frames.
- Oversize and FCS-error frames are dropped or flagged as configured.
- After a pause frame, transmission stops for the right number of quanta.

**PCIe tag and completion tracker** (requester side)
```systemverilog
typedef struct { int unsigned bytes_left; time issued; } req_t;
req_t outstanding[bit [9:0]];                         // keyed by Tag

function void on_mrd(bit [9:0] tag, int unsigned len_bytes);
  if (outstanding.exists(tag)) `uvm_error("PCIE", $sformatf("Tag %0d reused while outstanding", tag))
  outstanding[tag] = '{len_bytes, $time};
endfunction

function void on_cpld(bit [9:0] tag, int unsigned byte_count, int unsigned payload_bytes);
  if (!outstanding.exists(tag)) begin `uvm_error("PCIE", "Unexpected completion"); return; end
  if (byte_count != outstanding[tag].bytes_left) `uvm_error("PCIE", "Byte Count mismatch")
  outstanding[tag].bytes_left -= payload_bytes;
  if (outstanding[tag].bytes_left == 0) outstanding.delete(tag);  // all split completions arrived
endfunction
// plus: a periodic check for completion timeout (now - issued > limit)
```
**Other PCIe checks:**
- **Credits:** the transmitter never sends a TLP its credits don't cover. Model the 6 counters and compare at every TLP the transmitter sends.
- **Ordering:** a read or a completion never overtakes an earlier posted write in the same traffic class (unless RO is set).
- **Error injection:**
  - Corrupt an LCRC → expect a Nak and a replay.
  - Drop an Ack → expect a replay-timer timeout.
  - Poisoned TLP (EP=1) → the receiver flags it.
  - Unsupported Request → expect a UR completion.
- In practice you'd use a commercial PCIe VIP (Synopsys, Cadence). Interviewers want to know you understand *what* it checks.

### 6.5 Corner-case checklist (say these unprompted)
| Protocol | Corner cases |
|---|---|
| Valid/ready | 0 and long backpressure; ready before valid; reset mid-handshake; single-cycle valid pulses |
| APB | 0 wait states; long PREADY stalls; PSLVERR; back-to-back transfers without PSEL dropping |
| AXI | W before AW; AW and the last W in the same cycle; max outstanding; ID reuse; out-of-order responses; narrow and unaligned transfers; sparse WSTRB; 4 KB edge; error responses mid-burst; 256-beat INCR |
| Async FIFO | Write clock ≫ read clock and the reverse; simultaneous full + write and empty + read; reset in each domain separately; equal clocks with a phase offset |
| PCIe | Split completions; MPS/MRRS edges; credit starvation; tag exhaustion; replay; completion timeout; link retrain during traffic |
| Ethernet | 64 / 1518 / 1519 / jumbo frames; runts; short-payload padding; back-to-back minimum IFG; pause mid-frame; FCS error; underrun |

### 6.6 "The scoreboard reports a mismatch. How do you debug it?"
A good answer walks through these steps:
1. **Read the error message.** Note the transaction, the simulation time, and the expected vs actual values.
2. **Classify the failure:**
   - Wrong data?
   - Missing transaction?
   - Extra transaction?
   - Right data, wrong order?

   Each class points to a different kind of bug.
3. **Check the reference model first.** Make sure the testbench isn't the one that's wrong.
4. **Go to the waveform at the failure time.**
   - Find the handshake where the bad value was captured.
   - Trace it backward through the DUT pipeline until you find the point where it went wrong.
5. **Check whether an assertion fired earlier.** The first error is usually the real one; later errors are often fallout from it.
6. **Reproduce with the same seed,** add debug prints, and make the test as small as possible.
7. **Fix the bug, then close the gap:**
   - Add a regression test with that seed.
   - Add a cover point for the scenario that exposed the bug.
   - Ask why your coverage didn't flag the scenario earlier.

---

## Suggested order for working through this
1. Valid/ready and the skid buffer. Write the SVA from memory.
2. APB. Write a monitor and its assertions.
3. AXI4. Do 10 WRAP and 4 KB problems by hand, recite the dependency rules, write the WLAST checker.
4. Async FIFO. Re-derive the RTL on paper, then do 3 depth problems.
5. PCIe. Practise explaining the layers, posted vs non-posted, credits, split completions and replay without notes.
6. Ethernet. Memorize the frame format, do the line-rate math, write the CRC function.
7. Part 6 as mock answers. For each protocol, practise saying out loud: "Here's my agent, my checks, my coverage, my corner cases."
