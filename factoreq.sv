module factoreq #(
    parameter int N = 24,
    parameter int B = 5,
    parameter int FIELD_W = 255,
    parameter logic [FIELD_W-1:0] MODULUS =
        FIELD_W'(255'h73eda753299d7d483339d80809a1d80553bda402fffe5bfeffffffff00000001)
) (
    input  logic clk, rst_n,
    input  logic start_valid,
    output logic start_ready,
    input  logic [N-1:0][FIELD_W-1:0] r_in,
    input  logic challenge_valid,
    output logic challenge_ready,
    input  logic [FIELD_W-1:0] challenge,
    output logic out_valid,
    input  logic out_ready,
    output logic [(1<<B)-1:0] out_mask,
    output logic [(1<<B)-1:0][FIELD_W-1:0] out_values,
    output logic out_last,
    output logic [$clog2(N+1)-1:0] out_round,
    output logic done,
    output logic [FIELD_W-1:0] final_eq
);
    localparam int LANES = 1 << B;
    localparam int HALF = LANES / 2;
    localparam int GROUPS = (N + B - 1) / B;
    localparam int ROUND_W = $clog2(N+1);

    localparam int COUNT_W = (N > B ? N : B) + 1;

    typedef logic [FIELD_W-1:0] fe_t;
    localparam fe_t ONE = fe_t'(1);

    typedef enum logic [3:0] {
        IDLE, INIT_SEED, INIT_EXPAND, STREAM, WAIT_CHALLENGE,
        BIND_FACTOR, BIND_SCALAR, REDUCE, APPEND, REDUCE_TAIL
    } state_t;

    state_t state;
    fe_t tables [GROUPS][LANES];
    fe_t residual [HALF];
    logic [N-1:0][FIELD_W-1:0] r;
    fe_t scalar, saved_challenge, bound_factor;
    logic [ROUND_W-1:0] round_index;
    int unsigned group_index, bit_index, entry;
    int unsigned remaining, active_after_bind, init_var, append_var;
    int unsigned entries_this_step;

    function automatic fe_t add_mod(input fe_t a, b);
        logic [FIELD_W:0] sum;
        sum = {1'b0, a} + {1'b0, b};
        if (sum >= {1'b0, MODULUS})
            sum = sum - {1'b0, MODULUS};
        return fe_t'(sum);
    endfunction

    function automatic fe_t sub_mod(input fe_t a, b);
        if (a >= b)
            return a - b;
        return fe_t'({1'b0, a} + {1'b0, MODULUS} - {1'b0, b});
    endfunction

    assign remaining = N - int'(round_index);
    assign active_after_bind = (remaining + B - 2) / B;
    assign init_var = group_index * B + bit_index;
    assign append_var = int'(round_index) + (group_index + 1) * B;
    assign entries_this_step = 1 << bit_index;
    assign start_ready = state == IDLE;
    assign challenge_ready = state == WAIT_CHALLENGE;

    // One multiplier serves initialization, scalar updates and all tables.
    fe_t mul_a, mul_b, mul_result, lower_entry, upper_entry, pair_sum;
    always_comb begin
        mul_a = '0;
        mul_b = '0;
        case (state)
            INIT_EXPAND: begin
                mul_a = tables[group_index][entry];
                mul_b = (init_var < N) ? r[init_var] : ONE;
            end
            BIND_FACTOR: begin
                mul_a = saved_challenge;
                mul_b = sub_mod(add_mod(r[round_index], r[round_index]), ONE);
            end
            BIND_SCALAR: begin
                mul_a = scalar;
                mul_b = bound_factor;
            end
            APPEND: begin
                mul_a = residual[entry];
                mul_b = (append_var < N) ? r[append_var] : ONE;
            end
            default: ;
        endcase
    end
    factoreq_field_mul #(FIELD_W, MODULUS) maintenance_mul (
        .a(mul_a), .b(mul_b), .result(mul_result)
    );
    assign upper_entry = mul_result;
    assign lower_entry =
        ((state == INIT_EXPAND && init_var >= N) ||
         (state == APPEND && append_var >= N)) ? mul_a : sub_mod(mul_a, mul_result);
    assign pair_sum = add_mod(tables[group_index][2*entry],
                              tables[group_index][2*entry+1]);

    // Each token covers one consecutive block of Boolean assignments.
    // Registers carry the block address through the higher-table product stages.
    logic [N-1:0] block_base;
    logic issued_last, pipe_advance, issue, issue_last;
    logic [GROUPS-1:0] valid_pipe, last_pipe;
    logic [N-1:0] base_pipe [GROUPS];
    logic [COUNT_W-1:0] next_base, total_values;
    fe_t product_pipe [GROUPS];
    fe_t lane_product [LANES];

    assign next_base = COUNT_W'(block_base) + COUNT_W'(LANES);
    assign total_values = COUNT_W'(1) << remaining;
    assign issue_last = next_base >= total_values;
    assign issue = state == STREAM && !issued_last;
    assign pipe_advance = !out_valid || out_ready;
    assign valid_pipe[0] = issue;
    assign last_pipe[0] = issue_last;
    assign base_pipe[0] = block_base;
    assign product_pipe[0] = scalar;

    for (genvar g = 1; g < GROUPS; g++) begin : higher_stage
        fe_t factor, product;
        logic [B-1:0] table_address;
        assign table_address = B'(base_pipe[g-1] >> (g*B));
        assign factor = (remaining > g*B) ? tables[g][table_address] : ONE;
        factoreq_field_mul #(FIELD_W, MODULUS) higher_mul (
            .a(product_pipe[g-1]), .b(factor), .result(product)
        );
        always_ff @(posedge clk) begin
            if (!rst_n)
                valid_pipe[g] <= 1'b0;
            else if (pipe_advance) begin
                valid_pipe[g] <= valid_pipe[g-1];
                if (valid_pipe[g-1]) begin
                    product_pipe[g] <= product;
                    base_pipe[g] <= base_pipe[g-1];
                    last_pipe[g] <= last_pipe[g-1];
                end
            end
        end
    end

    for (genvar lane = 0; lane < LANES; lane++) begin : output_lane
        factoreq_field_mul #(FIELD_W, MODULUS) lane_mul (
            .a(product_pipe[GROUPS-1]), .b(tables[0][lane]),
            .result(lane_product[lane])
        );
        always_ff @(posedge clk) begin
            if (pipe_advance && valid_pipe[GROUPS-1]) begin
                out_values[lane] <= lane_product[lane];
                out_mask[lane] <= COUNT_W'(lane) < total_values;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            out_valid <= 1'b0;
            out_last <= 1'b0;
            out_round <= '0;
        end else if (pipe_advance) begin
            out_valid <= valid_pipe[GROUPS-1];
            if (valid_pipe[GROUPS-1]) begin
                out_last <= last_pipe[GROUPS-1];
                out_round <= round_index;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= IDLE;
            done <= 1'b0;
            final_eq <= '0;
            round_index <= '0;
            block_base <= '0;
            issued_last <= 1'b0;
            group_index <= 0;
            bit_index <= 0;
            entry <= 0;
        end else begin
            done <= 1'b0;
            case (state)
                IDLE: if (start_valid) begin
                    r <= r_in;
                    scalar <= ONE;
                    round_index <= '0;
                    block_base <= '0;
                    issued_last <= 1'b0;
                    group_index <= 0;
                    state <= INIT_SEED;
                end
                INIT_SEED: begin
                    tables[group_index][0] <= ONE;
                    bit_index <= 0;
                    entry <= 0;
                    state <= INIT_EXPAND;
                end
                INIT_EXPAND: begin
                    tables[group_index][entry] <= lower_entry;
                    tables[group_index][entry + entries_this_step] <= upper_entry;
                    if (entry + 1 == entries_this_step) begin
                        entry <= 0;
                        if (bit_index + 1 == B) begin
                            if (group_index + 1 == GROUPS)
                                state <= STREAM;
                            else begin
                                group_index <= group_index + 1;
                                state <= INIT_SEED;
                            end
                        end else
                            bit_index <= bit_index + 1;
                    end else
                        entry <= entry + 1;
                end
                STREAM: begin
                    if (issue && pipe_advance) begin
                        block_base <= N'(next_base);
                        issued_last <= issue_last;
                    end
                    if (out_valid && out_ready && out_last)
                        state <= WAIT_CHALLENGE;
                end
                WAIT_CHALLENGE: if (challenge_valid) begin
                    saved_challenge <= challenge;
                    state <= BIND_FACTOR;
                end
                BIND_FACTOR: begin
                    bound_factor <= add_mod(sub_mod(ONE, r[round_index]), mul_result);
                    state <= BIND_SCALAR;
                end
                BIND_SCALAR: begin
                    scalar <= mul_result;
                    if (remaining == 1) begin
                        final_eq <= mul_result;
                        done <= 1'b1;
                        state <= IDLE;
                    end else begin
                        group_index <= 0;
                        entry <= 0;
                        state <= (remaining > B) ? REDUCE : REDUCE_TAIL;
                    end
                end
                REDUCE: begin
                    residual[entry] <= pair_sum;
                    if (entry + 1 == HALF) begin
                        entry <= 0;
                        state <= APPEND;
                    end else
                        entry <= entry + 1;
                end
                APPEND: begin
                    tables[group_index][entry] <= lower_entry;
                    tables[group_index][entry + HALF] <= upper_entry;
                    if (entry + 1 == HALF) begin
                        entry <= 0;
                        if (group_index + 1 == active_after_bind) begin
                            round_index <= round_index + 1'b1;
                            block_base <= '0;
                            issued_last <= 1'b0;
                            state <= STREAM;
                        end else begin
                            group_index <= group_index + 1;
                            state <= REDUCE;
                        end
                    end else
                        entry <= entry + 1;
                end
                // After the last full-width round, only T0 has live variables.
                // Ascending writes cannot overwrite any pair still to be read.
                REDUCE_TAIL: begin
                    tables[0][entry] <= pair_sum;
                    if (entry + 1 == (1 << (remaining - 1))) begin
                        round_index <= round_index + 1'b1;
                        block_base <= '0;
                        issued_last <= 1'b0;
                        state <= STREAM;
                    end else
                        entry <= entry + 1;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule
