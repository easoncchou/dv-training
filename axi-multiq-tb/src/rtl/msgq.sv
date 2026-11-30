// msgq.sv
//
// A node's message queue: NUM_FIFOS hardware RX FIFOs that other nodes push
// into over an AXI4-Lite slave port. Sending is not handled here: a node's
// CPU sends a message by issuing an AXI4-Lite write directly to the
// destination node's RX data slot.
//
//   remote CPUs ─ AXI-Lite slave ─► [RX FIFO 0..N-1] ─ rx_* ─► local logic
//
// Each node owns a 2**NODE_ADDR_BITS byte window in the system address map;
// only the low NODE_ADDR_BITS of the address are decoded here, the
// interconnect is responsible for routing the window to this slave.
//
// Slave register map (offset within the node window, word = DATA_W bits):
//   [0 ... half)       RX data: write to slot i pushes the word into RX FIFO i
//   [half ... end)     RX status: read slot i returns
//                        [31:16] count, [1] full, [0] empty
// where half = 2**(NODE_ADDR_BITS-1) and slot i is at offset i * (DATA_W/8).
//
// Backpressure: a write to a full RX FIFO is not stalled. It is dropped and
// answered with SLVERR; the sending CPU is expected to retry (or poll the
// status register first). This keeps the interconnect from deadlocking when
// two nodes fill each other's FIFOs. Writes with a partial WSTRB, writes to
// the status region, reads of the data region and out-of-range slots also
// get SLVERR.

module msg_queue #(
    parameter int              NUM_FIFOS      = 4,
    parameter int              FIFO_DEPTH     = 16,   // per RX FIFO, power of 2
    parameter int              DATA_W         = 32,   // AXI4-Lite: 32 or 64
    parameter int              ADDR_W         = 32,
    parameter int              NODE_ADDR_BITS = 12,   // 4 KiB window per node

    localparam int STRB_W   = DATA_W / 8,
    localparam int ADDR_LSB = $clog2(STRB_W),
    localparam int SLOT_W   = NODE_ADDR_BITS - 1 - ADDR_LSB,
    localparam int CNT_W    = $clog2(FIFO_DEPTH + 1)
) (
    input  logic                                 clk,
    input  logic                                 rst_n,

    // ---------------- local RX side (one handshake per FIFO) ----------------
    output logic [NUM_FIFOS-1:0]                 rx_valid,
    input  logic [NUM_FIFOS-1:0]                 rx_ready,
    output logic [NUM_FIFOS-1:0][DATA_W-1:0]     rx_data,
    output logic [NUM_FIFOS-1:0][CNT_W-1:0]      rx_count,

    // ---------------- AXI4-Lite slave (incoming messages) ----------------
    input  logic [ADDR_W-1:0]                    s_awaddr,
    input  logic [2:0]                           s_awprot,
    input  logic                                 s_awvalid,
    output logic                                 s_awready,
    input  logic [DATA_W-1:0]                    s_wdata,
    input  logic [STRB_W-1:0]                    s_wstrb,
    input  logic                                 s_wvalid,
    output logic                                 s_wready,
    output logic [1:0]                           s_bresp,
    output logic                                 s_bvalid,
    input  logic                                 s_bready,
    input  logic [ADDR_W-1:0]                    s_araddr,
    input  logic [2:0]                           s_arprot,
    input  logic                                 s_arvalid,
    output logic                                 s_arready,
    output logic [DATA_W-1:0]                    s_rdata,
    output logic [1:0]                           s_rresp,
    output logic                                 s_rvalid,
    input  logic                                 s_rready
);

    localparam logic [1:0] RESP_OKAY   = 2'b00;
    localparam logic [1:0] RESP_SLVERR = 2'b10;

    initial begin
        assert (DATA_W == 32 || DATA_W == 64)
            else $fatal(1, "msg_queue: AXI4-Lite DATA_W must be 32 or 64");
        assert (NUM_FIFOS >= 1 && NUM_FIFOS <= (1 << SLOT_W))
            else $fatal(1, "msg_queue: NUM_FIFOS does not fit in the node window");
        assert (CNT_W <= 16)
            else $fatal(1, "msg_queue: FIFO_DEPTH too large for status register");
    end

    // =========================================================================
    // RX FIFOs
    // =========================================================================
    logic [NUM_FIFOS-1:0] rx_push;
    logic [NUM_FIFOS-1:0] rx_full;
    logic [NUM_FIFOS-1:0] rx_empty;
    logic [DATA_W-1:0]    push_data;

    for (genvar i = 0; i < NUM_FIFOS; i++) begin : g_rx_fifo
        sync_fifo #(
            .WIDTH (DATA_W),
            .DEPTH (FIFO_DEPTH)
        ) u_rx_fifo (
            .clk      (clk),
            .rst_n    (rst_n),
            .wr_valid (rx_push[i]),
            .wr_ready (),            // push is gated on !rx_full below
            .wr_data  (push_data),
            .rd_valid (rx_valid[i]),
            .rd_ready (rx_ready[i]),
            .rd_data  (rx_data[i]),
            .count    (rx_count[i]),
            .full     (rx_full[i]),
            .empty    (rx_empty[i])
        );
    end

    // =========================================================================
    // AXI4-Lite slave: write channel
    // AW and W are captured independently (either may arrive first). Once both
    // are held and the B channel is free, the push is attempted and B issued.
    // =========================================================================
    logic                  aw_held, w_held;
    logic [ADDR_W-1:0]     aw_addr_q;
    logic [DATA_W-1:0]     w_data_q;
    logic [STRB_W-1:0]     w_strb_q;

    assign s_awready = !aw_held;
    assign s_wready  = !w_held;

    wire wr_fire = aw_held && w_held && (!s_bvalid || s_bready);

    // decode the held write
    wire [NODE_ADDR_BITS-1:0] wr_off      = aw_addr_q[NODE_ADDR_BITS-1:0];
    wire                      wr_is_stat  = wr_off[NODE_ADDR_BITS-1];
    wire [SLOT_W-1:0]         wr_slot     = wr_off[ADDR_LSB +: SLOT_W];
    wire                      wr_in_range = (int'(wr_slot) < NUM_FIFOS);
    wire                      wr_full_strb = &w_strb_q;
    wire                      wr_target_full = wr_in_range && rx_full[wr_slot];
    wire                      wr_ok = !wr_is_stat && wr_in_range && wr_full_strb
                                      && !wr_target_full;

    assign push_data = w_data_q;

    always_comb begin
        rx_push = '0;
        if (wr_fire && wr_ok) rx_push[wr_slot] = 1'b1;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_held   <= 1'b0;
            w_held    <= 1'b0;
            aw_addr_q <= '0;
            w_data_q  <= '0;
            w_strb_q  <= '0;
            s_bvalid  <= 1'b0;
            s_bresp   <= RESP_OKAY;
        end else begin
            if (s_awvalid && s_awready) begin
                aw_held   <= 1'b1;
                aw_addr_q <= s_awaddr;
            end
            if (s_wvalid && s_wready) begin
                w_held   <= 1'b1;
                w_data_q <= s_wdata;
                w_strb_q <= s_wstrb;
            end

            if (wr_fire) begin
                aw_held  <= 1'b0;
                w_held   <= 1'b0;
                s_bvalid <= 1'b1;
                s_bresp  <= wr_ok ? RESP_OKAY : RESP_SLVERR;
            end else if (s_bvalid && s_bready) begin
                s_bvalid <= 1'b0;
            end
        end
    end

    // =========================================================================
    // AXI4-Lite slave: read channel (status registers)
    // =========================================================================
    wire [NODE_ADDR_BITS-1:0] rd_off      = s_araddr[NODE_ADDR_BITS-1:0];
    wire                      rd_is_stat  = rd_off[NODE_ADDR_BITS-1];
    wire [SLOT_W-1:0]         rd_slot     = rd_off[ADDR_LSB +: SLOT_W];
    wire                      rd_ok       = rd_is_stat && (int'(rd_slot) < NUM_FIFOS);

    assign s_arready = !s_rvalid || s_rready;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_rvalid <= 1'b0;
            s_rdata  <= '0;
            s_rresp  <= RESP_OKAY;
        end else if (s_arvalid && s_arready) begin
            s_rvalid <= 1'b1;
            s_rresp  <= rd_ok ? RESP_OKAY : RESP_SLVERR;
            s_rdata  <= '0;
            if (rd_ok) begin
                s_rdata[31:16] <= 16'(rx_count[rd_slot]);
                s_rdata[1]     <= rx_full[rd_slot];
                s_rdata[0]     <= rx_empty[rd_slot];
            end
        end else if (s_rvalid && s_rready) begin
            s_rvalid <= 1'b0;
        end
    end

endmodule
