// Reference modular multiplier. Replace this combinational datapath with
// target-specific field arithmetic before using it for timing or area estimates.
module factoreq_field_mul #(
    parameter int FIELD_W = 255,
    parameter logic [FIELD_W-1:0] MODULUS =
        FIELD_W'(255'h73eda753299d7d483339d80809a1d80553bda402fffe5bfeffffffff00000001)
) (
    input  logic [FIELD_W-1:0] a, b,
    output logic [FIELD_W-1:0] result
);
    logic [2*FIELD_W-1:0] product;
    assign product = a * b;
    assign result = FIELD_W'(product % (2*FIELD_W)'(MODULUS));
endmodule
