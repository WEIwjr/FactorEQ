# FactorEQ RTL

This repository contains a standalone SystemVerilog implementation of the
FactorEQ equality-polynomial generator described in our HASP 2026 paper.

[Read the paper on ACM Digital Library](https://doi.org/10.1145/3857307.3857315)

`factoreq.sv` implements a single equality context with `N` variables and
`B` variables per factor table. The defaults are `N=24`, `B=5` and the
255-bit BLS12-381 scalar field. Set `MODULUS` explicitly when changing
fields. Inputs are canonical residues in `[0, MODULUS)`. The controller
uses 32-bit table indices and assumes `N >= 1` and `1 <= B <= 30`.

- One `start_valid && start_ready` transfer captures the whole point
  `r_in`. Reset is synchronous and active low.
- After table construction, each `out_valid && out_ready` transfer
  delivers a block of `2**B` consecutive Boolean assignments, with the
  current variable varying fastest. Lane `p` is valid when
  `out_mask[p]` is set. Adjacent lanes `2*j` and `2*j+1` form a PE
  input pair. `out_round` is zero-based, and `out_last` marks the
  final block of that round.
- Send one challenge through `challenge_valid && challenge_ready` per
  round. The generator accepts it after the last block is consumed.
  After the last challenge, `done` pulses for one cycle and `final_eq`
  holds the equality polynomial evaluated at all challenges.

The high-order table stages pass one product per cycle after pipeline
fill and broadcast it to the low-order lanes. Backpressure freezes the
entire pipeline. The shared maintenance multiplier handles table
construction, scalar binding and all table expansions. A repack
currently uses two consecutive phases, each taking `2**(B-1)` cycles
per table. The tail simply contracts the live prefix of the lowest
table by pairwise addition. These schedules should be accounted for
separately from the paper's maintenance-cycle estimates.

The modular multiplier is a combinational multiplication and remainder
reference. The implementation has no validated frequency or area target.
The PE itself and OpenCheck's six-context arithmetic scheduling are
outside this standalone generator.

Run the finite-field checks from the repository root:

```sh
build_dir="$(mktemp -d)"
verilator --binary --timing --assert --top-module tb_factoreq \
  --Mdir "$build_dir" factoreq_field_mul.sv factoreq.sv tb_factoreq.sv
"$build_dir/Vtb_factoreq"
```

## Citation

If you use FactorEQ in your research, please cite the paper.

```bibtex
@inproceedings{wei2026factoreq,
  author    = {Wei, Jingren and Teodorescu, Radu},
  title     = {{FactorEQ}: A Materialization-Free Hardware Architecture for Equality Polynomial Generation in {SumCheck}},
  booktitle = {Proceedings of the 15th International Workshop on Hardware and Architectural Support for Security and Privacy},
  year      = {2026},
  pages     = {71--75},
  publisher = {Association for Computing Machinery},
  doi       = {10.1145/3857307.3857315},
  url       = {https://doi.org/10.1145/3857307.3857315}
}
```
