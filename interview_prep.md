# New-Grad DV Interview Prep

Tailored to your resume (Qualcomm DV, Alphawave SoC verification, JasperGold) and the `axi-multiq-tb` project.

---

## 0. What the interviews look like

From Glassdoor, Reddit, and Blind reports:

- **Format.** Usually a recruiter call, one technical phone or video screen, then 3–6 technical rounds of 30–60 minutes each. Qualcomm reports describe "5 rounds onsite, 4 technical" and "6 interviewers, ~30 min each." Some companies (Qualcomm India, AMD) add an online test first.
- **Every round starts with "walk me through your resume or project."** Then they dig into whatever you mention. Your internships and this project are where you're most exposed, and also where you can score the most.
- **Topics, roughly in order of how often they come up:**
  1. SystemVerilog language and OOP (class, virtual, polymorphism, constraints, fork/join, mailbox/semaphore)
  2. Writing SVA assertions
  3. UVM architecture (component vs object, phases, factory, config_db, sequences)
  4. Digital design (setup/hold, metastability, CDC, **async FIFO**, FSMs, FIFO depth calculations)
  5. "How would you verify X?" (FIFO, arbiter, cache, your own design)
  6. Computer architecture basics (pipelines, hazards, caches)
  7. Light coding in C/C++/Python (strings, bit manipulation)
  8. Sometimes transistor-level basics (CMOS gates). Qualcomm has asked people to "draw an AND gate with transistors."
- **What interviewers reward**, according to an r/chipdesign commenter: structured reasoning over memorized UVM trivia. When you get a "how would you verify X" question, always answer in the same order: **features → checks → stimulus → coverage → corner cases**.

---

## 1. Questions your resume will trigger

Prepare a 60-second answer for each of these, then expect two levels of follow-up. Stay at the level of generic architecture so you don't break your NDA. "I can't share specifics, but in general…" is a normal and accepted answer.

### Qualcomm: SoC control and SerDes integration
- What is a SerDes? What does it look like at the block level? (PLL/CDR, serializer, line coding such as 8b/10b or 128b/130b, equalization, link training, PRBS loopback)
- What was the "control system"? Which interfaces did you drive? Register programming through APB/AXI?
- **"Tell me about a hard bug you debugged in Verdi."** This question is almost guaranteed. Use STAR: symptom → how you narrowed it down (waveforms, finding the first point where DUT and model diverged, assertions) → root cause (RTL bug, testbench bug, or spec ambiguity) → fix → what you added so it can't come back (a check, a coverage point, a regression test).
- What is an ATE functional pattern? How is a pre-silicon simulation turned into a tester pattern (VCD → STIL/WGL)? Why do post-silicon validation at all, and how is it different from pre-silicon DV?
- What did the AI-assisted automation actually do? How did you verify its output was correct?

### Alphawave: SoC verification, infrastructure, formal
- How was the UVM environment structured? Which agents, scoreboards, and RAL did it use?
- How does a regression system work? (Jenkins jobs, random seeds, pass/fail bucketing, rerunning failures with the same seed, tracking coverage across runs)
- How did you measure the 50% reduction in error-parsing time?
- **Formal / JasperGold.** Expect questions like:
  - Formal vs simulation: what is each good at? Formal is exhaustive on small blocks (control logic, arbiters, FIFOs, protocol checkers). Simulation scales to the full system.
  - `assert` vs `assume` vs `cover`. Why do you need assumptions? (To constrain the inputs to legal behavior.) What goes wrong with an over-constrained environment? (Real bugs get hidden; that's why you write covers.)
  - A bounded proof vs a full proof. What causes state-space explosion, and what are the remedies? (Abstraction, cut points, smaller parameters, case splitting.)
  - What a counterexample (CEX) is and how you debug one. What a vacuous pass is.

### Projects
- **Guitar amp.** FIR vs IIR (an FIR filter is always stable and can have linear phase; an IIR needs fewer taps but has feedback and can go unstable). How a delay line works (circular buffer). What soft clipping does (tanh-like curve). What "memory-related timing issues" means.
- **Turret.** I2C (2 wires, open drain, start/stop conditions, ACK/NACK, 7-bit addressing). Why use DMA plus double buffering (the CPU can process one buffer while DMA fills the other, so frames don't tear). UART framing (start bit, data, parity, stop bit).
- **MetroTune.** How do you divide a clock? Why should a counter-generated clock be replaced by a clock **enable** in FPGA logic? (Generated clocks cause skew and timing-analysis problems; an enable keeps everything in one clock domain.) Draw the FSM.

---

## 2. Your project: axi-multiq-tb

Right now the repo has RTL (`msgq.sv`, `sync_fifo.sv`), a spec, and a verification plan, but **no testbench yet**. The verification plan is strong. The architecture, the reference-model timing notes, the SVA list, and the coverage plan are exactly the kind of thinking interviewers want to see. But if you list the project, you will get asked "what bugs did you find?", so build at least a minimum environment before your interviews.

**Minimum version (1–2 weekends, can run free on EDA Playground):**
1. An AXI4-Lite master agent: sequence item, driver, monitor, sequencer
2. An RX agent that drives `rx_ready` with random backpressure
3. A scoreboard with per-FIFO queues, using the reference-model timing rules you already wrote
4. About 5 SVAs from section 4 of the plan, bound into the DUT
5. `smoke_test`, `fill_drain_test`, `error_resp_test`, and one `random_test`
6. One or two covergroups and a coverage report

> **Be careful how you describe it.** The README says "vibe code a design… work with claude." Don't lead with that in an interview. You can honestly say you used AI tools to speed up RTL drafting, and then show that **you** own the verification. Be ready to explain every line of `msgq.sv`, because interviewers will point at a line and ask "why?"

### Questions you should be able to answer about msgq

| Question | Answer to have ready |
|---|---|
| Why return SLVERR on a full FIFO instead of stalling? | If two nodes fill each other's FIFOs and both slaves stall, their writes block each other through the interconnect and the system deadlocks. Answering SLVERR immediately keeps the bus moving, and the sender retries. |
| What's the maximum write throughput? | One write every **2 cycles**. `s_awready = !aw_held`, so ready drops for the cycle where `wr_fire` happens. To reach 1 write per cycle, also accept a new AW/W in the `wr_fire` cycle, or add a skid buffer. |
| Why is reference-model timing tricky? | Fullness is judged at the `wr_fire` cycle, so a pop in the same cycle does **not** free a slot for that write. A status read samples the state at the AR handshake. If the model infers timing from completed AXI transactions alone, it will predict wrong responses in these corner cases. That's why the plan uses a whitebox monitor on `rx_push` and on the pop handshake. |
| What happens if `wr_slot >= NUM_FIFOS`? | `rx_full[wr_slot]` indexes out of range and returns X in simulation, but `wr_in_range && …` forces the result to 0. It's worth an assertion that `rx_push` never contains X. |
| Why must `FIFO_DEPTH` be a power of 2? | So the pointers wrap naturally when they overflow. The FIFO uses a separate `count` register for full/empty, so it doesn't need an extra pointer bit. |
| AXI rule: can valid depend on ready? | **No.** A source must not wait for READY before asserting VALID, or the two sides can deadlock. The other direction is allowed: READY may wait for VALID. The msgq accepts AW and W independently and in either order, which follows the rule. |
| How do you know you're done verifying? | The exit criteria in section 8 of the plan: all tests pass across all configs with 100+ seeds, 100% functional coverage or waived holes, line and branch code coverage, and non-vacuous SVAs. |

**Small spec inconsistencies** (good to mention because they show attention to detail, and you should fix them):
- `msgq.md` says `sync_fifo` "is not in the repo yet," but it is.
- `msgq.md` says `FIFO_DEPTH` is "power of 2, at most 65535." The real maximum is **32768**, because `CNT_W <= 16` requires `DEPTH + 1 <= 65536` and DEPTH has to be a power of 2.

---

## 3. Core knowledge: questions with short answers

### SystemVerilog
- **`logic` vs `wire` vs `reg`:** `logic` is a 4-state data type that can have a single driver, either procedural or a continuous assign. `wire` is a net and can have multiple drivers (resolved). `reg` is the old Verilog name for the same thing as `logic`.
- **2-state vs 4-state:** `bit`/`int` hold 0 and 1 only. `logic`/`integer` also hold X and Z. If you use 2-state types in a testbench, X values from the DUT become 0 and bugs disappear.
- **`==` vs `===`:** `==` returns X if either operand contains X or Z. `===` compares X and Z literally. Use `===` or `!==` in scoreboards.
- **Arrays:** fixed, dynamic (`new[n]`), queue (`[$]`, with push/pop), associative (`[key_type]`, sparse, good for modeling memory).
- **Task vs function:** a function cannot consume time and returns a value. A task can consume time (`@`, `#`, `wait`).
- **static vs automatic:** an automatic variable gets new storage on every call, which matters for recursion and for forked threads. Class methods are automatic by default.
- **virtual method:** the call is resolved by the object's actual type at runtime, not by the type of the handle. That's polymorphism, and it's the basis of UVM factory overrides.
- **Shallow vs deep copy:** `new obj` copies handles, so nested objects are shared. A deep copy needs a custom `copy()` that also copies the nested objects.
- **`rand` vs `randc`:** `randc` cycles through every value in a random order before repeating any value.
- **`pre_randomize` / `post_randomize`:** hooks that run before and after the solver.
- **`fork…join` / `join_any` / `join_none`:** `join` waits for all threads, `join_any` waits for the first, `join_none` waits for none. `disable fork` kills remaining child threads. Classic trap: in `for` + `fork…join_none`, the loop variable must be copied into an `automatic` variable inside the fork, or every thread sees the final value.
- **mailbox / semaphore / event:** a mailbox is a FIFO between threads (`put`/`get`; bounded or unbounded). A semaphore is a key count used for mutual exclusion over a shared resource. An event is a sync point (`->e`, `@e`, `wait(e.triggered)`).
- **Clocking block:** sets when the testbench samples and drives relative to the clock edge, which removes races between the testbench and the DUT. Use it with a **virtual interface**, which is how class-based code reaches signals.
- **Blocking vs non-blocking:** use `<=` in sequential logic so all flops update together. Use `=` in combinational logic. Mixing them causes races between simulation and synthesis.
- **`always_comb` / `always_ff` / `always_latch`:** these state intent, and tools can check it. For example, `always_comb` warns you about an inferred latch.

### UVM
- **Component vs object:** a `uvm_component` is part of the static hierarchy, has phases, has a parent, and exists for the whole simulation (driver, monitor, env). A `uvm_object` is transient data (sequence items, sequences, configs).
- **Phases:** build → connect → end_of_elaboration → start_of_simulation → **run** (a task, the only phase that consumes time; it runs in parallel with 12 sub-phases such as reset, configure, main, and shutdown) → extract → check → report → final. Build runs top-down (a parent creates its children). Connect runs bottom-up.
- **`new()` vs `type_id::create()`:** `create` goes through the factory, so a test can override the type (for example, swap the driver for an error-injecting driver) without editing the env.
- **`uvm_config_db`:** passes virtual interfaces and configs down the hierarchy with `set` and `get`, scoped by path.
- **Objections:** `raise_objection` and `drop_objection` keep the run phase alive. When every objection is dropped, the phase ends.
- **Sequence → sequencer → driver handshake:** the sequence calls `start_item(req)`, `req.randomize()`, then `finish_item(req)`. The driver calls `seq_item_port.get_next_item(req)`, drives it, then `item_done()`.
- **TLM / analysis ports:** a monitor `write()`s to an analysis port and broadcasts to any number of subscribers, such as a scoreboard or a coverage collector. Analysis ports are non-blocking.
- **Virtual sequence / virtual sequencer:** coordinates sequences across several agents. You'd use one in msgq to run AXI writes and RX backpressure together.
- **RAL (register abstraction layer):** a model of the DUT's registers. Supports frontdoor/backdoor access, mirror/predict, and built-in register tests.
- **Why have a monitor separate from the driver?** It makes the agent reusable in passive mode, for example watching an internal bus at system level. It also means checks are based on what actually happened on the bus, not on what the driver intended to send.

### Verification concepts
- **Directed vs constrained-random:** directed tests are fast to write for known cases. Constrained-random tests plus coverage find the cases you didn't think of.
- **Code coverage vs functional coverage:** code coverage (line, branch, toggle, FSM, condition) is automatic and tells you what RTL was exercised. Functional coverage is your own definition of which features and scenarios happened. 100% code coverage does **not** mean the design is verified. Code coverage can't tell you about features that are missing, or about scenarios like "FIFO full and a pop in the same cycle."
- **Covergroup pieces:** coverpoints, bins (`bins`, `illegal_bins`, `ignore_bins`, transition bins `(a => b)`), crosses, and sampling (`.sample()` or a clocking event).
- **How to debug a failing test:** reproduce it with the same seed. Find the **first** error, not the last. Use the waveform plus the transaction log. Decide whether the bug is in the DUT, the testbench, or the spec. Write the smallest directed test that reproduces it. After the fix, add the scenario to the regression.
- **Black-box vs white-box checking:** black-box checks only use the ports. White-box checks also probe internal signals, as your reference-model timing note does.
- **Scoreboard types:** in-order (FIFO), out-of-order (match by ID or address), and predictor plus comparator.

### Digital design
- **Setup and hold time:** data must be stable for some time before the clock edge (setup) and after it (hold). A setup violation is fixed by slowing the clock or shortening the logic path. A hold violation is fixed by adding delay, and it does **not** depend on clock frequency.
- **Metastability and the 2-flop synchronizer:** use the 2-flop synchronizer for single-bit signals only. Multi-bit values need Gray code, a handshake, or an async FIFO.
- **Async FIFO (very commonly asked):** the read and write pointers are Gray-coded so only 1 bit changes per increment, and each pointer is synchronized into the other clock domain. Pointers have N+1 bits. **Empty:** the read pointer equals the synchronized write pointer. **Full:** the top two bits of the Gray pointers differ and the rest are equal. Synchronization delay makes the flags **pessimistic**, which is safe.
- **FIFO depth calculation:** the writer writes an 80-word burst at 200 MHz (1 word per cycle). The reader reads 1 word per cycle at 100 MHz. The burst takes 80 / 200 MHz = 400 ns, and the reader drains 40 words in that time. **Depth = 80 − 40 = 40.**
- **Latch inference:** happens when a combinational block doesn't assign an output on every path (missing `else` or `default`).
- **Other classics:** Mealy vs Moore FSMs, a sequence-detector FSM (such as "1011", overlapping), a divide-by-3 clock with 50% duty cycle (needs both clock edges), a mux built from gates, a CMOS NAND/NOR/inverter, and an AND gate as NAND followed by an inverter.

### AXI
- 5 channels: AW, W, B, AR, R. Each channel is independent and uses a VALID/READY handshake.
- AXI4-Lite has no bursts and no IDs, and every transfer is the full data width. Full AXI4 has bursts (INCR, WRAP, FIXED), IDs, out-of-order responses, and multiple outstanding transactions.
- Responses: OKAY, EXOKAY, SLVERR, DECERR. An interconnect returns DECERR when no slave matches the address.
- `WSTRB` gives byte-lane write enables.

### Computer architecture (lighter coverage)
- 5-stage pipeline. Hazards are structural, data (fixed with forwarding or stalls), and control (fixed with branch prediction or flushes).
- Caches: direct-mapped vs set-associative, write-back vs write-through, the 3 Cs of misses. MESI coherence at a high level.
- Virtual memory, TLBs, and page tables at a basic level.

---

## 4. Coding exercises: practice writing these by hand

**Constraints**
```systemverilog
class c;
  rand bit [7:0] arr[10];
  rand bit [31:0] x;
  rand bit [15:0] oh;

  constraint c_unique   { unique {arr}; }
  // the same thing without the unique keyword:
  // constraint c_unique2 { foreach (arr[i]) foreach (arr[j]) if (i < j) arr[i] != arr[j]; }
  constraint c_sorted   { foreach (arr[i]) if (i > 0) arr[i] > arr[i-1]; }
  constraint c_sum      { arr.sum() with (int'(item)) == 500; }  // the cast avoids an 8-bit overflow
  constraint c_pow2     { x != 0; (x & (x - 1)) == 0; }
  constraint c_onehot   { $countones(oh) == 1; }
  constraint c_dist     { x dist { 0 := 10, [1:100] :/ 80, [101:$] :/ 10 }; }
endclass
```
Also know: `solve…before`, `soft` constraints, `constraint_mode(0)`, `rand_mode(0)`, inline `randomize() with {}`, and what happens on a constraint conflict (`randomize()` returns 0, so always check the return value).

**SVA**
```systemverilog
// a request must be acknowledged within 1 to 5 cycles
a_req_ack: assert property (@(posedge clk) disable iff (!rst_n) req |-> ##[1:5] ack);

// B channel: valid stays high and the response stays stable until ready
a_b_hold: assert property (@(posedge clk) disable iff (!rst_n)
  s_bvalid && !s_bready |=> s_bvalid && $stable(s_bresp));

// no pushes into a full FIFO, and at most one push per cycle
a_no_push_full: assert property (@(posedge clk) disable iff (!rst_n) (rx_push & rx_full) == '0);
a_onehot_push:  assert property (@(posedge clk) disable iff (!rst_n) $onehot0(rx_push));
```
Know `|->` (overlapping) vs `|=>` (non-overlapping), `##`, `[*n]` vs `[->n]` vs `[=n]`, `$rose`, `$fell`, `$stable`, `$past`, `throughout`, `within`, the vacuous pass, and immediate vs concurrent assertions.

**FIFO scoreboard** (an AMD interview asked for exactly this)
```systemverilog
class fifo_sb;
  bit [31:0] q[$];
  function void on_push(bit [31:0] d); q.push_back(d); endfunction
  function void on_pop(bit [31:0] d);
    bit [31:0] exp;
    if (q.size() == 0) begin $error("pop while model empty"); return; end
    exp = q.pop_front();
    if (d !== exp) $error("mismatch: exp=%h got=%h", exp, d);
  endfunction
  function void final_check();
    if (q.size() != 0) $error("%0d entries never popped", q.size());
  endfunction
endclass
```
Follow-up questions to expect: How would you make it out-of-order? (An associative array keyed by ID.) How does it work for an **async** FIFO? (The same in-order model works. Only the sampling changes: push in the write clock domain, pop in the read clock domain.)

**Other common ones:** write a synchronous FIFO in Verilog; write a sequence detector FSM; count the 1s in an integer (`n & (n-1)`); reverse the bits of an integer; write a generator → driver → monitor → scoreboard with mailboxes (no UVM); write a UVM driver's `run_phase`.

---

## 5. Behavioral questions (keep 4–5 STAR stories ready)

- A hard bug you found. Use your best Verdi story.
- A disagreement with a designer about whether something was a bug or intended behavior. (The answer should be: go back to the spec, and if the spec is ambiguous, raise it.)
- Something you automated, and the impact. Use the regression and log infrastructure at Alphawave.
- A time you had to learn something quickly. JasperGold, or SerDes.
- Why DV instead of design?

---

## 6. Three-week plan

| Week | Focus |
|---|---|
| 1 | Write out answers to section 1. Review SV/OOP and digital design (section 3). Do 2 constraint and 2 SVA exercises a day. Start the msgq testbench on EDA Playground. |
| 2 | UVM in depth (ChipVerify, Verification Academy). Finish the msgq agent, scoreboard, and SVAs. Practice async FIFO, CDC, and FIFO-depth questions out loud. |
| 3 | Run fill/drain, error, and random tests, and collect coverage. Push to GitHub and add the project to the resume. Do mock interviews: explain msgq on a whiteboard in 5 minutes, and answer "how would you verify an arbiter / a cache / an async FIFO" using features → checks → stimulus → coverage. |

**Resources:** ChipVerify (SV/UVM tutorials), Verification Academy (UVM cookbook, free), EDA Playground (free simulators with UVM), *SystemVerilog for Verification* by Spear (Chris Spear), Cliff Cummings' SNUG papers on async FIFOs and CDC (the classic reference), and the r/chipdesign and r/FPGA search bars for recent interview threads.

---

## Sources
- [Glassdoor: Qualcomm DV interview (new grad, San Diego)](https://www.glassdoor.com.au/Interview/Qualcomm-Interview-E640-RVW29261463.htm)
- [Glassdoor: Design verification engineer interview questions](https://static.glassdoor.it/Interview/design-verification-engineer-interview-questions-SRCH_KO0,28_IP13.htm)
- [Glassdoor: Qualcomm interview reports](https://www.glassdoor.fr/Entretien/Qualcomm-Entretien-E640-RVW77292106.htm)
- [r/chipdesign thread snapshot (Jan 2026)](https://reddit.sentinel-team.org/posts/1qp5z80/snapshots/2026-01-29T00%3A50%3A41.11254Z)
- [Blind: DV interview at Google](https://www.teamblind.com/post/having-a-design-verification-interview-with-google-5h7fcaaq)
- [vlsiweb DV question bank](https://vlsiweb.com/?p=80)
- [PracHub: ASIC verification fundamentals (SV/UVM/CDC/arch)](https://prachub.com/interview-questions/asic-verification-fundamentals-across-systemverilog-uvm-cdc-and-architecture)
- [Glassdoor: design verification questions (CDC / async FIFO reports)](https://static.glassdoor.com.mx/Interview/design-verification-interview-questions-SRCH_KO0,19_IP30.htm)
- [1point3acres: Nvidia DV interview experience](https://www.1point3acres.com/interview/thread/1053788)
