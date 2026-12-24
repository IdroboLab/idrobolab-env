# Slurm submission files for the project containers on Perlmutter

Template job scripts per node type and QOS. All take the payload as
arguments (`sbatch -A "$NERSC_PROJECT" <script>.sbatch my_script.py [args...]`; the `ptyrad_*` ones take a
ptyrad params file, `sbatch -A "$NERSC_PROJECT" <script>.sbatch params.yaml [options...]`), locate the image
via `$IMAGE` (default `$IDROBOLAB_IMAGE` from `env.sh`, a full reference to
`ghcr.io/idrobolab/idrobolab:latest`, else `idrobolab`; overridable at submit time with
`IMAGE=... sbatch -A "$NERSC_PROJECT" ...`). A bare name resolves to
`ghcr.io/${IMAGE_OWNER:-idrobolab}/<name>:${TAG:-latest}`, so `TAG` and
`IMAGE_OWNER` take effect only together with a bare name (`IMAGE=idrobolab TAG=v2`);
a value containing `/` is used verbatim, which is how any other image is given.
The templates mount `$SCRATCH`, `$CFS`, and `$HOME` when present. The exceptions
are `abtem_uv_gpu_shared.sbatch` and `abtem_uv_gpu_node.sbatch`, which run abTEM
from a uv environment on the host (`~/venvs/abtem`) and use no container, and
`build_idrobolab_image.sbatch`, which builds the image (no payload; its header has the
submit command).

The `--account` lines hold the placeholder **`<project>`**, your NERSC project
(`$NERSC_PROJECT`, exported by `setup-user.sh`): one account for CPU and GPU jobs. Slurm
rejects a job that still carries the placeholder: pass the account when you submit,
`sbatch -A "$NERSC_PROJECT" gpu_1gpu_shared.sbatch ...`, which overrides the line, or replace
the placeholder in your copy. With `NERSC_PROJECT` exported and `env.sh` sourced
(`perlmutter/helpers/setup-user.sh`, in a new shell), `sbatch` and `salloc` add
`-A "$NERSC_PROJECT"` themselves (see below), so the explicit `-A` is only needed in a shell that has
not sourced `env.sh`. The interactive launchers (`interactive_*.sh`) read
`$NERSC_PROJECT` themselves.

## `sbatch` and `salloc` add the account

`env.sh` defines `sbatch` and `salloc` shell functions (from `core/shell/accounts.sh`) that add
`-A "$NERSC_PROJECT"`, for CPU and GPU jobs alike, so `sbatch gpu_1gpu_shared.sbatch my_script.py`
needs no `-A` and no edit of the template. An `-A` or `--account` of your own, a non-empty
`SBATCH_ACCOUNT` or `SALLOC_ACCOUNT`, or an unset `NERSC_PROJECT` leave the command unchanged;
`srun` is not covered. The project is the value `NERSC_PROJECT` had when `env.sh` was sourced: after
you change it in a running shell, pass `-A` or source `env.sh` again. [`account-kinds.txt`](account-kinds.txt) lists each template as `cpu` or
`gpu` (a new template gets a line); the `account-kinds` workflow checks it, or by hand on Perlmutter,
from the top of a clone, with `pytest` available:

```bash
. perlmutter/env.sh
HPCENV_ACCOUNT_CHECK_TABLE="$PWD/perlmutter/jobs/account-kinds.txt" pytest core/shell/test_accounts.py -k test_consumer_template
```

(an absolute table path). Both kinds get the same account here, so the table checks that every
listed template is found and gets `-A "$NERSC_PROJECT"`.

**On the `_g` suffix: not needed.** NERSC's [Perlmutter timeline](https://docs.nersc.gov/systems/perlmutter/timeline/)
records the change (6 June 2022): "Users can now use just -A <account name> (i.e., the extra
_g is no longer needed) for jobs requesting GPU resources." The `<project>_g` accounts
still exist and still work, but nothing here needs them.

The check behind that, on Perlmutter 2026-08-19: Slurm remaps a GPU job submitted with the
plain account to the `_g` pool. Both submissions below were recorded under `<project>_g`, on
every step:

```
$ sacctmgr -nP show assoc user=$USER format=account | sort -u
<project>
<project>_g

$ sbatch -A "$NERSC_PROJECT"   -C gpu -q debug -N1 -t1 --wrap=true     # no suffix
$ sbatch -A "$NERSC_PROJECT"_g -C gpu -q debug -N1 -t1 --wrap=true     # suffix
$ sacct -j <jobid1>,<jobid2> -o JobID,Account
JobID           Account
<jobid1>        <project>_g      <- submitted as <project>
<jobid1>.ba+    <project>_g
<jobid2>        <project>_g      <- submitted as <project>_g
<jobid2>.ba+    <project>_g
```

A real GPU run behaves the same: a job submitted `-A "$NERSC_PROJECT"` recorded
`<project>_g` alongside `gres/gpu:a100=4`. The running-jobs page's "the one without the
trailing `_g`" (in its CPU-only MPI example) names the CPU account.

To find your own accounts on another project, use `-P`: `sacctmgr` truncates
columns by default, which is exactly how a wrong account name goes unnoticed.

```bash
sacctmgr -nP show assoc user=$USER format=account | sort -u
```

## Script ↔ resource matrix

| Script | Constraint / QOS | Resources | Cost per wallclock hour | Licenses | Intended use |
|---|---|---|---|---|---|
| `gpaw_cpu_singlenode.sbatch` | `cpu` / `regular` | 1 node, 128 ranks, 512 GB | 1 CPU node-hr | `scratch,cfs` | GPAW MPI on one node |
| `gpaw_cpu_multinode.sbatch` | `cpu` / `regular` | 4 nodes × 128 ranks | 4 CPU node-hr | `scratch,cfs` | Large GPAW SCF |
| `build_idrobolab_image.sbatch` | `cpu` / `shared` | half a node (128 CPUs), 3 h | 0.5 CPU node-hr | `scratch` | Maintainer only: build, push and migrate the image (see its header) |
| `gpu_1gpu_shared.sbatch` | `gpu` / `shared` | 1 A100, 32 logical cores | **0.25** GPU node-hr | `scratch,cfs` | **Default for GPU work** — dev, abTEM, orb, torch |
| `gpu_2gpu_shared.sbatch` | `gpu` / `shared` | 2 A100, 64 logical cores | **0.5** GPU node-hr | `scratch,cfs` | One process, or one abTEM calculation over 2 GPUs (dask-cuda) |
| `abtem_uv_gpu_shared.sbatch` | `gpu` / `shared` | 1 or 2 A100 (two `#SBATCH` lines), 32 or 64 logical cores | **0.25** / **0.5** GPU node-hr | none (set by you) | abTEM from your own uv environment (`~/venvs/abtem`), no container |
| `abtem_uv_gpu_node.sbatch` | `gpu` / `regular` | 1 node, 4 tasks × 1 A100 | 1 GPU node-hr | `scratch` | Four independent single-GPU abTEM runs (a sweep) from `~/venvs/abtem` |
| `gpu_4gpu_node.sbatch` | `gpu` / `regular` | 1 node, 4×A100 40 GB, 256 GB | 1 GPU node-hr | `scratch,cfs` | One process driving 4 GPUs |
| `ptyrad_1gpu_shared.sbatch` | `gpu` / `shared` | 1 A100, 32 logical cores | **0.25** GPU node-hr | `scratch,cfs` | **Default for ptyrad**: `ptyrad run <params.yaml>` on one GPU |
| `ptyrad_2gpu_shared.sbatch` | `gpu` / `shared` | 2 A100, 64 logical cores | **0.5** GPU node-hr | `scratch,cfs` | One ptyrad reconstruction over 2 GPUs (`accelerate launch`), or with `SEEDS=random` two independent ones, each with its own random seed (`SEEDS=<n>`: seeds n, n+10⁶) |
| `ptyrad_4gpu_node.sbatch` | `gpu` / `regular` | 1 node, 4×A100 40 GB, 256 GB | 1 GPU node-hr | `scratch,cfs` | One ptyrad reconstruction over 4 GPUs (`accelerate launch`), or with `SEEDS=random` four independent ones, each with its own random seed (`SEEDS=<n>`: seeds n, n+10⁶, n+2·10⁶, n+3·10⁶) |
| `gpu_4gpu_hbm80g.sbatch` | `gpu&hbm80g` / `regular` | 1 node, 4×A100 **80 GB** | 1 GPU node-hr | `scratch,cfs` | complex128 EMCD, exact-S₂, big S-matrix budgets |
| `gpu_multinode_mpi.sbatch` | `gpu` / `regular` | 2 nodes × 4 ranks, 1 GPU/rank | 2 GPU node-hr | `scratch,cfs` | GPU-parallel GPAW and other MPI codes |
| `debug_gpu.sbatch` | `gpu` / `debug` | 1 GPU, ≤30 min | 1 GPU node-hr | `scratch,cfs` | Smoke tests before a long run |
| `interactive_gpu.sh` | `gpu` / `interactive` | 1 node, ≤4 h | 1 GPU node-hr | `scratch,cfs` | Shell in the container (helper, not sbatch) |
| `interactive_gpu_shared.sh` | `gpu` / `shared_interactive` | 1 or 2 A100 (`GPUS=`), 32 or 64 logical cores, ≤4 h | **0.25** / **0.5** GPU node-hr | `scratch,cfs` | Shell in the container (helper, not sbatch) |
| `interactive_jupyter.sh` | `gpu` / `shared_interactive` | 1 A100, 32 logical cores, 2 h | **0.25** GPU node-hr | `scratch,cfs` | JupyterLab in the container + the `ssh -L` line to reach it (helper, not sbatch) |

**Licenses** are the NERSC file-system licenses each script declares; choosing them: [page 4](../../docs/perlmutter/04-jobs.md#file-system-licenses).

Which of these to use for abTEM, in the container or from your own uv environment, is
the subject of [page 7](../../docs/perlmutter/07-abtem.md).

## Node hardware

| | CPU node | GPU node |
|---|---|---|
| Count | 3,072 | 1,536 (40 GB) + 256 (80 GB) |
| CPU | 2× AMD EPYC 7763 (Milan) | 1× AMD EPYC 7763 (Milan) |
| Cores | 128 physical / 256 logical, 2 sockets, NPS=4 | 64 physical / 128 logical |
| Memory | 512 GB DDR4 | 256 GB DDR4 |
| GPUs | — | 4× A100, 40 GB HBM2 (1555 GB/s) or 80 GB HBM2e (2039 GB/s), NVLink3 |
| NIC | 1× Slingshot-11 | 4× Slingshot-11 |

`--cpus-per-task` follows NERSC's rule of thumb — logical CPUs per task =
`2 × ⌊physical_cores / tasks_per_node⌋`, i.e. `2 × ⌊128/n⌋` on CPU nodes and
`2 × ⌊64/n⌋` on GPU nodes. That is where `-c 2` (128 ranks/CPU node) and
`-c 32` (4 ranks/GPU node) come from.

## QOS limits and charging

Charge = `walltime_hours × nodes × QOS_factor × charge_factor`, and
Perlmutter's charge factor is **1.0** for both node types.

| QOS | Max nodes | Max time | Submit/run limit | QOS factor |
|---|---|---|---|---|
| `regular` | unlimited | 48 h | 5000 / — | 1.0 (0.75 for GPU jobs ≥128 nodes) |
| `interactive` | 4 | 4 h | 2 / 2 | 1.0 |
| `debug` | 8 | 30 min | 5 / 2 | 1.0 |
| `shared` | 0.5 | 48 h | 5000 / — | prorated by fraction of node |
| `preempt` | 128 | 48 h | 5000 / — | 0.25 GPU, 0.5 CPU (min 2 h guaranteed) |
| `overrun` | unlimited | 48 h | 5000 / — | 0 (only when out of allocation) |
| `jupyter` | 4 | 6 h | 1 / 1 | 1.0 |

**`shared` is a batch QOS; `shared_interactive` is its interactive twin.** Both
give you a fraction of a node charged by the fraction held, but a session
submitted to `shared` waits behind regular batch work — which is exactly what
makes an interactive notebook or GUI unusable. Use `shared` from `sbatch`,
`shared_interactive` from `salloc`. `interactive_jupyter.sh` and the nionswift
launcher both default to `shared_interactive`; its own limits are not tabulated
here because they have not been checked against `sacctmgr` on-cluster.

When an allocation does not start, `squeue --me -o "%i %q %P %T %r"` shows the
QOS it landed in and the pending reason, and `scontrol show job <id>` gives the
full picture. A session that ends up in an unexpected QOS is worth stopping
rather than waiting out.

**Use `shared` for 1–2 GPU jobs.** NERSC policy asks for it, and it is 4×
cheaper: a 1-GPU shared job gets 16 physical cores + 64 GB and is charged
0.25 node-hours per hour; 2 GPUs gets 32 cores + 128 GB at 0.5.

## How MPI is launched (important — differs from Delta)

On Perlmutter the container runtime is **podman-hpc**, and MPI integration is
a supported first-class feature rather than something to be hand-wired:

- `srun` launches **one container per rank**, and `podman-hpc run --mpi`
  bind-mounts the host Cray MPICH over the container's MPICH at runtime.
  Both provide `libmpi.so.12` (the image builds MPICH 4.3.2 from source with
  shared libs precisely for this), so the ranks link against Cray's
  Slingshot-optimised build and form one `MPI_COMM_WORLD`.
- This means **none of Delta's hybrid library-injection machinery is needed
  here** — no `APPTAINER_CONTAINLIBS`, no manual `/opt/cray` binds, no
  `LD_LIBRARY_PATH` surgery. Compare [`delta/jobs/gpaw_cpu_multinode.sbatch`](../../delta/jobs/gpaw_cpu_multinode.sbatch)
  to see what that saves.
- Single-node and multi-node use the **same** mechanism, so unlike on Delta
  there is no riskier multi-node code path.
- **Fallback**: drop `--mpi` and the container's own MPICH runs over TCP.
  Correct results, lower bandwidth — fine for modest rank counts.
- Do not combine `--nccl-cu12` (NERSC's Slingshot-tuned NCCL plugin) with
  `--mpi`: the ranks then run as separate 1-rank jobs. GPU GPAW across ranks
  needs `-e GPAW_NO_GPU_MPI=1`. Both are explained in the comments of
  [`gpu_multinode_mpi.sbatch`](gpu_multinode_mpi.sbatch), which applies them.
- Do not add `--network=no_vni`: podman-hpc 5.8.2 rejects it together with `--mpi`
  ("can only set extra network names, selected mode host conflicts with bridge").
  On earlier podman-hpc it avoided a misleading `No space left on device` at
  multi-node MPI init; whether that failure occurs on 5.8.2 is untested, and no
  other remedy is documented here.

## First-run checklist

```bash
# on a Perlmutter login node, once:
../helpers/update-image.sh idrobolab # pulls into the shared CFS store
                                     # and fixes its permissions
podman-hpc images --digests          # record the digest with your results
# (a locally BUILT image also needs `podman-hpc migrate <tag>` to be visible
#  on compute nodes; pulled images are migrated automatically)

sbatch -A "$NERSC_PROJECT" debug_gpu.sbatch   # runs the built-in smoke test:
                                     #   GPUs visible, abtem/cupy/torch/gpaw versions,
                                     #   a small abTEM multislice on the GPU,
                                     #   4-rank Cray-MPICH world
```

Interactive equivalent (a shell in the container on the compute node):

```bash
./interactive_gpu_shared.sh          # 1 A100 slice, 1 h; GPUS=2 for two
./interactive_gpu.sh                 # a whole node, 4 A100
```

Notebook in the browser on your laptop:

```bash
./interactive_jupyter.sh              # 1 A100 slice, shared_interactive, 2 h — 0.25 node-hr/h
QOS=interactive GPUS=4 ./interactive_jupyter.sh    # whole node, 4x the charge
# paste the ssh -L line it prints on your laptop, open the URL with its host
# replaced by localhost, token unchanged
```

Full runbook for both routes — hub kernels and self-allocated sessions —
with knobs and troubleshooting: [jupyter.md](../../docs/perlmutter/reference/jupyter.md).

The container needs `-p <port>:<port>` for the port to exist on the node —
binding `0.0.0.0` inside the container is not enough, and `/proc/net/dev`
inside the container looks like host networking but is not. See
docs/perlmutter/reference/podman-hpc.md, "Networking".

## Gotchas

- **Your script needs `if __name__ == "__main__":` if it uses multiple GPUs.**
  dask-cuda starts workers with multiprocessing's **spawn** method (it must —
  `fork` is unsafe once a CUDA context exists), and spawn *re-imports the main
  module* in every child. A script that does its work at module level therefore
  re-runs that work in each worker, which tries to start a cluster of its own:

  ```
  RuntimeError:
      An attempt has been made to start a new process before the
      current process has finished its bootstrapping phase.
  ```

  The giveaway is your own output repeating N times before the traceback, plus
  `Port 8787 is already in use. Perhaps you already have a cluster running?`.
  Nothing about the container or Slurm is wrong. Move everything that *does*
  something under the guard:

  ```python
  def main():
      atoms = read("structure.cif")      # was at module level
      ...                                # everything else too
  if __name__ == "__main__":
      main()
  ```

  Definitions (functions, classes, constants) can stay at module level — they
  are what the child needs to import. The payload
  `../../shared/verification/multigpu_abtem/verify_multigpu.py` is written this way if you
  want a template.

- **`GPAW_MPI_BACKEND=cgpaw` is mandatory under `srun`.** The image ships
  GPAW 26.7.0, and since 26.7.0 GPAW aborts at import with *"GPAW appears
  to be running inside MPI launcher, but MPI parallelism is disabled"* when
  an MPI launcher starts plain `python`. Every MPI template here exports it;
  add it to any new one. (`gpaw python` avoids the flag but swallows script
  arguments, which is why the projects use plain `python`.)
- **podman-hpc mounts nothing by default.** Apptainer on Delta inherits
  `$HOME` and `$PWD` for free; podman-hpc does not. Every path the job reads
  or writes — inputs, outputs, PAW setups, branch checkouts — needs an
  explicit `-v host:container`, and the templates set `--workdir` for the same
  reason.
- **CFS has two names, and the container only knows the one you mount.**
  `/global/cfs/projectdirs/<project>` is a symlink to
  `/global/cfs/cdirs/<project>`; your login shell accepts either, `$CFS` is the
  `cdirs` spelling, and submitting from the other used to fail before the
  payload ever started:

  ```
  Error: workdir "/global/cfs/projectdirs/<project>/..." does not exist on container <id>
  ```

  The templates' `add_mount` now resolves each path with `pwd -P` and mounts
  every CFS tree under **both** names — `/global/cfs/cdirs/<project>` and
  `/global/cfs/projectdirs/<project>`, each mounted from its own name so the
  container mirrors the cluster's own layout. Either spelling works, as the
  submit directory and in paths handed to the payload; `--workdir` itself is
  set to the canonical `cdirs` path, which is the one guaranteed to be mounted.
  Keep that helper if you copy a
  template, and add campaign directories with `add_mount <dir>`: it also skips
  a path already covered by a broader mount, which podman would otherwise
  reject as a duplicate destination. Append to `$MOUNTS` by hand only when the
  host and container paths differ, as the commented-out branch-checkout
  overrides do.
- **Never pass `--mem` with `--gpus` on the `shared` QOS.** Slurm derives a
  core count from `--mem` as well as from `--cpus-per-task`, takes the larger,
  and the GPU shared queue requires *exactly* 32 logical cores per GPU:

  ```
  salloc: error: Logical queue gpu_shared_ss11 requires you to request 32.0
  cores per GPU, job requested 38 cores (adjusted for memory) for 1 GPUs
  ```

  64 GB works out to 38 cores at the node's ~1.7 GB per logical core, so
  spelling out the memory share is what breaks the request. Ask for
  `--cpus-per-task=$((32 * gpus))` and nothing else; the slice arrives with
  its proportional memory (~55 GB per GPU) regardless. `sbatch --test-only -A "$NERSC_PROJECT" ...`
  checks a template against the queue rules without charging anything.
- **`salloc <command>` runs the command on the LOGIN node.** Only `srun`
  steps land on the allocated node. `salloc` with *no* command is the case
  that drops you onto a compute node; passing a command overrides that, and
  the failure is silent — the work runs on a shared login node with no GPU
  while the allocation sits idle and is charged. The giveaway is a hostname
  reading `loginNN` right after Slurm said `Nodes nidNNNNNN are ready`. Both
  interactive helpers wrap the payload in `srun` for this reason, and take
  the node name for the tunnel from `$SLURM_NODELIST` rather than `hostname`.
- **`$SCRATCH` (`/pscratch/sd/<first-letter>/<user>`) is purged**: any file
  not *accessed* in 8 weeks is deleted. Campaign results belong on `$CFS`
  (`/global/cfs/cdirs/<project>`), not scratch.
- **Never name a working directory (or output dir) `gpaw`.** The dev packages
  are editable installs, so a `gpaw/` subdirectory in the CWD shadows the
  real package through the namespace-package finder and you get
  `ImportError: cannot import name 'GPAW_NO_C_EXTENSION' from 'gpaw'`. Same
  trap for `gpaw_weaver`, `abtem`. Branch checkouts belong at
  `$SCRATCH/code/gpaw`, mounted onto `/opt/src/gpaw`.
- **For one-liner `python -c` checks, use `python -P`** (drops CWD from
  `sys.path`). Do *not* add `-P` to `python src/script.py` runs — it also
  drops the script's own directory and breaks sibling imports.
- **The `&` in `-C gpu&hbm80g`** is a Slurm operator. Unquoted is fine inside
  an `#SBATCH` line; on a command line it must be quoted or the shell
  backgrounds the job.
- **Always set `--time`.** The default is short and jobs die without warning.

## Testing status

One row per template or script; the second column is what the repository records about
running it on Perlmutter: a date where the repo has one, "run, not recorded"
where it only says the script was run, otherwise "not yet run". The group should test
every template systematically (short time limit, e.g. `sbatch -A "$NERSC_PROJECT" -t 00:10:00`; note the job
ID, date, image digest and result in the PR) and update this table.

| Template / script | Recorded on Perlmutter |
|---|---|
| `debug_gpu.sbatch` | not yet run (two `--wrap=true` jobs on 2026-08-19 tested the account mapping) |
| `gpu_1gpu_shared.sbatch` | not yet run (its `--mem` removal of 2026-08-27 is recorded as "not yet run on-cluster") |
| `gpu_2gpu_shared.sbatch` | not yet run |
| `gpu_4gpu_node.sbatch` | not yet run |
| `gpu_4gpu_hbm80g.sbatch` | not yet run |
| `gpu_multinode_mpi.sbatch` | run as a 2-node job on 2026-11-23 from this branch before `--nccl-cu12` was removed (run line `--mpi --gpu --nccl-cu12`, no `--network=no_vni`): 8 separate 1-rank jobs. Its current run line was tested by hand on 2026-11-24 (2 nodes × 4 ranks, `:dev`, GPU GPAW H2 with `GPAW_NO_GPU_MPI=1` completed); not yet run as a batch job |
| `gpaw_cpu_singlenode.sbatch` | not yet run |
| `gpaw_cpu_multinode.sbatch` | run as a 2-node job on 2026-11-23 without `--network=no_vni` (8 ranks, `COMPLETED`, `:latest`) |
| `abtem_uv_gpu_shared.sbatch` | not yet run |
| `abtem_uv_gpu_node.sbatch` | not yet run |
| `build_idrobolab_image.sbatch` | 2026-12-21, job 63628224: release-candidate build of `00a1d2f` (PR #30), LAMMPS ctest 627/627, built, pushed and migrated in 1:25 h on a full node; 2026-12-24, job 63789794: release-candidate build of `125829e` (PR #35, two stages at a time), LAMMPS ctest 627/627, built, pushed and migrated in 1:16 h on half a node, unreclaimable memory peak 139 GiB of 238 GiB |
| `ptyrad_1gpu_shared.sbatch`, `ptyrad_2gpu_shared.sbatch`, `ptyrad_4gpu_node.sbatch` | run as batch jobs on 2026-11-04 (ptyrad 1.0.0, a demo cut to 20 iterations, `--time=00:15:00`, the 4-GPU ones in `-q debug`): 1 GPU; 2 GPU `accelerate` and `FIRST_SEED=1`; 4 GPU `accelerate` and `FIRST_SEED=1`. All five ended `COMPLETED` with exit code 0, and each wrote its reconstruction, `FIRST_SEED` one folder per seed (`_seed1`, `_seed1000001`, ...). The five jobs above used an earlier seed mechanism, `FIRST_SEED`, since replaced by `SEEDS`. The current seed handling ran the same day (1 GPU, drawn seed; 2 GPU, `SEEDS=random`), both `COMPLETED` with exit code 0: ptyrad logged each drawn seed as "provided by CLI argument", and the `SEEDS=random` runs wrote folders ending `_seed<k>` with their two distinct seeds |
| `examples/abtem/abtem_gpu_example.py` | not yet run on Perlmutter (only `--device cpu`, on a workstation, 2026-10-06) |
| `interactive_gpu.sh` | not yet run since its `srun` fix of 2026-08-27 |
| `interactive_gpu_shared.sh` | not yet run |
| `interactive_jupyter.sh` | run 2026-08-27 on nid001012, no job ID recorded (commit 4322e26) |
| `../verification/multigpu_abtem/multigpu_verify.sbatch` | not yet run |

A real 4-A100 GPU run on 2026-08-19, and a multi-GPU run without the `__main__` guard
that failed that day (see Gotchas, commit 46938b2), are not tied to a template in the
repo, so the rows above stay "not yet run".
