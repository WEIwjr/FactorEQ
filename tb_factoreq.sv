module factoreq_case #(
    parameter int N = 11,
    parameter int B = 3
) (
    input logic clk, rst_n,
    output bit finished
);
    localparam int P = 97;
    localparam int W = 7;
    localparam int LANES = 1 << B;
    typedef logic [W-1:0] fe_t;

    logic start_valid, start_ready, challenge_valid, challenge_ready;
    logic out_valid, out_ready, out_last, done;
    logic [N-1:0][W-1:0] r_in;
    logic [LANES-1:0][W-1:0] out_values;
    logic [LANES-1:0] out_mask;
    logic [$clog2(N+1)-1:0] out_round;
    fe_t challenge, final_eq;
    int unsigned challenges [N];
    int cycle;

    factoreq #(N, B, W, fe_t'(P)) dut (.*);

    // Exercise both continuous service and stalls within and at the end of rounds.
    always @(negedge clk) begin
        if (rst_n) begin
            cycle <= cycle + 1;
            out_ready <= (cycle % 11 < 7);
        end
    end

    function automatic int unsigned direct_eq(input int t, index);
        int unsigned prod, x, r_value;
        prod = 1;
        for (int k = 0; k < N; k++) begin
            x = (k < t) ? challenges[k] : ((index >> (k-t)) & 1);
            r_value = int'(r_in[k]);
            prod = prod * (((P + 1 - r_value) * (P + 1 - x) + r_value*x) % P) % P;
        end
        return prod;
    endfunction

    initial begin
        wait (rst_n);
        for (int trial = 0; trial < 3; trial++) begin
            @(negedge clk);
            for (int k = 0; k < N; k++) begin
                r_in[k] = fe_t'((17 + 19*k + 31*trial) % P);
                challenges[k] = (9 + 11*k + 13*trial) % P;
            end
            if (trial == 1) begin
                r_in[0] = 0;
                r_in[N-1] = 1;
                challenges[0] = 1;
            end
            start_valid = 1;
            do @(posedge clk); while (!start_ready);
            @(negedge clk);
            start_valid = 0;

            for (int t = 0; t < N; t++) begin
                int total;
                total = 1 << (N-t);
                for (int base = 0; base < total; base += LANES) begin
                    do @(posedge clk); while (!(out_valid && out_ready));
                    if (int'(out_round) != t || out_last != (base + LANES >= total))
                        $fatal(1, "N=%0d B=%0d round or last mismatch, round %0d base %0d",
                               N, B, t, base);
                    for (int lane = 0; lane < LANES; lane++) begin
                        if (out_mask[lane] != (base + lane < total))
                            $fatal(1, "N=%0d B=%0d lane mask mismatch", N, B);
                        if (out_mask[lane] && int'(out_values[lane]) != direct_eq(t, base + lane))
                            $fatal(1, "N=%0d B=%0d value mismatch, round %0d index %0d",
                                   N, B, t, base + lane);
                    end
                end
                @(negedge clk);
                challenge_valid = 1;
                challenge = fe_t'(challenges[t]);
                do @(posedge clk); while (!challenge_ready);
                @(negedge clk);
                challenge_valid = 0;
            end
            do @(posedge clk); while (!done);
            if (int'(final_eq) != direct_eq(N, 0))
                $fatal(1, "N=%0d B=%0d final evaluation mismatch", N, B);
        end
        $display("PASS N=%0d B=%0d", N, B);
        finished = 1;
    end

    // Once a round starts streaming, the pipeline has no intra-round bubbles.
    assert property (@(posedge clk) disable iff (!rst_n)
        out_valid && out_ready && !out_last |=> out_valid);

    // A stalled output is retained until the consumer accepts it.
    assert property (@(posedge clk) disable iff (!rst_n)
        out_valid && !out_ready |=>
        out_valid && $stable({out_values, out_mask, out_last, out_round}));
endmodule

module tb_factoreq;
    bit clk, rst_n;
    wire [5:0] finished;
    always #5 clk = !clk;

    factoreq_case #(11, 3) padded (clk, rst_n, finished[0]);
    factoreq_case #(6, 3) aligned (clk, rst_n, finished[1]);
    factoreq_case #(3, 5) short_case (clk, rst_n, finished[2]);
    factoreq_case #(1, 5) single (clk, rst_n, finished[3]);
    factoreq_case #(5, 1) narrow (clk, rst_n, finished[4]);
    factoreq_case #(8, 5) paper_width (clk, rst_n, finished[5]);

    initial begin
        repeat (3) @(negedge clk);
        rst_n = 1;
        wait (&finished);
        $finish;
    end
    initial begin
        #100000;
        $fatal(1, "Simulation timed out");
    end
endmodule
