# msg_queue

An AXI4-Lite slave that holds `NUM_FIFOS` receive FIFOs for one node. Other nodes send this node a message by writing a word to one of its FIFO slots, and local logic pops messages through the `rx_*` handshake ports.

The msgq does not send messages. A CPU sends one by writing directly to the destination node's FIFO slot through its own AXI master port.

```
remote CPUs ── AXI4-Lite slave ──► [RX FIFO 0 .. N-1] ── rx_* ──► local logic
```

Source: [src/rtl/msgq.sv](../src/rtl/msgq.sv). Depends on a `sync_fifo` module, which is not in the repo yet.

## Parameters

| Parameter        | Default | Description                                                  |
|------------------|---------|--------------------------------------------------------------|
| `NUM_FIFOS`      | 4       | Number of RX FIFOs                                            |
| `FIFO_DEPTH`     | 16      | Entries per FIFO (power of 2, at most 65535)                 |
| `DATA_W`         | 32      | AXI data width and message width (32 or 64)                  |
| `ADDR_W`         | 32      | AXI address width                                            |
| `NODE_ADDR_BITS` | 12      | Size of the node's address window (2^N bytes, 4 KiB by default) |

## Ports

| Port group  | Description                                                                |
|-------------|----------------------------------------------------------------------------|
| `clk`, `rst_n` | Clock and active-low asynchronous reset                                 |
| `rx_valid[i]`, `rx_ready[i]`, `rx_data[i]` | Valid/ready pop interface for FIFO `i`      |
| `rx_count[i]` | Number of entries currently in FIFO `i`                                  |
| `s_*`       | AXI4-Lite slave port (AW, W, B, AR, R channels). `*prot` is ignored          |

## Address map

The msgq decodes only the low `NODE_ADDR_BITS` of the address. The interconnect uses the bits above that to route each node's window to its msgq.

```
 bit:  NODE_ADDR_BITS-1 | ... slot ... | byte (ignored)
      ------------------+--------------+---------------
       0 = data region  | FIFO number  | log2(DATA_W/8) bits
       1 = status region|              |
```

Offsets with the default parameters (32-bit data, 4 KiB window, 4 FIFOs):

| Offset          | Write               | Read               |
|-----------------|---------------------|--------------------|
| `0x000 + 4*i`   | Push into FIFO `i`  | SLVERR             |
| `0x800 + 4*i`   | SLVERR              | Status of FIFO `i` |

With 64-bit data the slots are 8 bytes apart. Byte-offset bits are ignored, so a slot's unaligned addresses also reach that slot.

Status register format:

| Bits    | Field   |
|---------|---------|
| `31:16` | `count` |
| `1`     | `full`  |
| `0`     | `empty` |

### Sending a message

To send to FIFO `f` of node `n`:

```
addr = SYS_BASE_ADDR + (n << NODE_ADDR_BITS) + f * (DATA_W/8)
```

`SYS_BASE_ADDR` is a system address-map constant that only software and the interconnect use. The msgq does not need it.

### Choosing NODE_ADDR_BITS

The minimum is `1 + clog2(NUM_FIFOS) + clog2(DATA_W/8)`, which is 5 bits (32 bytes) with the defaults. The 4 KiB default matches MMU page size and the usual SoC peripheral alignment, and leaves room for more FIFOs or registers. A larger window costs only address space.

## Responses

| Access                                   | Response | Effect          |
|------------------------------------------|----------|-----------------|
| Full-strobe write to a valid, non-full FIFO | OKAY  | Word is pushed  |
| Write to a full FIFO                     | SLVERR   | Word is dropped |
| Write with a partial `WSTRB`             | SLVERR   | Word is dropped |
| Write to the status region               | SLVERR   | None            |
| Read of a valid status slot              | OKAY     | Returns status  |
| Read of the data region                  | SLVERR   | Returns 0       |
| Any access to a slot `>= NUM_FIFOS`      | SLVERR   | None            |

### Backpressure

A write to a full FIFO is answered immediately with SLVERR instead of being stalled. This keeps the interconnect from deadlocking when two nodes fill each other's FIFOs. The sender is responsible for retrying, either after a delay or after checking the destination's status register.

## Timing notes

- AW and W are accepted independently and in either order. The msgq holds one write at a time and does not accept the next AW or W until B for the current write is issued.
- B is issued the cycle after both AW and W are held, provided the B channel is free.
- Reads take one cycle. AR is accepted whenever R is empty or being accepted in the same cycle.
