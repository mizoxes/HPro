# The HPro books

Two volumes, one style (`hpro.sty`):

- **Volume I, Foundations** (`vol1.tex`, chapters in `vol1/`): the arithmetic, physics, logic, FPGAs and
  architecture behind HPro, and the ZCU104 on the bench. Written now.
- **Volume II, HPro: the design and its source**: every module, the source explained. Written once HPro is
  complete and its RTL cleaned up, from the design book (`docs/book`) and the plan's decisions.

Build (TeX Live, with latexmk), into the repo's `build/`:

    cd docs/textbook && latexmk -pdf -outdir=../../build/textbook vol1.tex
