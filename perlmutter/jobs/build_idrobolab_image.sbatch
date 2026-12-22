#!/bin/bash
# Build the idrobolab image (shared/containers/x86_64-cuda/idrobolab) on one Perlmutter CPU
# node with podman-hpc: stage the build context, run publish.sh (build, sources image, push
# to ghcr.io), then migrate the image to your podman-hpc squash store ($SCRATCH/storage), the
# store helpers/update-image.sh uses for dev builds and release candidates.
#
# A compute node, not a login node: a login node caps each user at 12.5 % of its CPUs and
# 30 GB of memory, too little for the QE, MAGMA, ELPA, LAMMPS and GPAW compiles. podman-hpc
# keeps the build store on the node (/tmp/<user>_hpc), so nothing of the build survives the
# job except the pushed and migrated images. The image is migrated also when the push fails;
# a job ended by its time limit loses it. The job builds the committed HEAD of the clone
# when the job starts, not when it was submitted. It builds from a shallow clone in node-local
# /tmp: podman-hpc's COPY reads each file's extended attributes, and $HOME on a compute node
# answers that with "protocol error".
#
# Submit from a Perlmutter login node, at the top of an idrobolab-env clone whose recipe is
# committed (a release candidate refuses uncommitted changes; TAG=dev does not):
#   CODE_DIR=<dir with the gpaw, gpaw-weaver and abTEM clones> \
#   GHCR_USER=<github-user> GITHUB_PACKAGE_TOKEN=<PAT with write:packages> \
#   sbatch -A "$NERSC_PROJECT" perlmutter/jobs/build_idrobolab_image.sbatch
# Check the node first (network, podman-hpc), a few minutes on the debug QOS:
#   PREFLIGHT_ONLY=1 CODE_DIR=... sbatch -A "$NERSC_PROJECT" -q debug -t 00:10:00 perlmutter/jobs/build_idrobolab_image.sbatch
#
# Environment (sbatch passes the submitting shell's environment to the job):
#   CODE_DIR                         required: the clones holding the commits in sources.txt
#   GHCR_USER, GITHUB_PACKAGE_TOKEN  required by publish.sh, which checks them before building
#   IMAGE, TAG                       as in publish.sh (ghcr.io/idrobolab/idrobolab, <VERSION>-rc)
#   PREFLIGHT_ONLY=1                 check network and podman-hpc on the node, then stop
#
# --licenses=scratch assumes the clones are in $HOME or $SCRATCH; add cfs when CODE_DIR or this
# clone is on CFS. The time limit is about twice the measured run: a release-candidate build
# (LAMMPS ctest included) from an empty store took 1:25 h (2026-12-21, pushed and migrated).
#
#SBATCH --job-name=build-idrobolab
#SBATCH --account=<project>   # <- replace, or pass sbatch -A "$NERSC_PROJECT" (README.md)
#SBATCH --constraint=cpu
#SBATCH --qos=regular
#SBATCH --nodes=1
#SBATCH --exclusive
#SBATCH --time=03:00:00
#SBATCH --licenses=scratch
#SBATCH --mail-type=END,FAIL
#SBATCH --output=%x_%j.out

stamp() { echo "== $(date -u +%FT%TZ) $*"; }

# Under sbatch, $0 is Slurm's copy of the script; the original path gives the repository.
script=$(scontrol show job "$SLURM_JOB_ID" -o | grep -oP 'Command=\K\S+')
REPO=$(cd "$(dirname "$script")/../.." && pwd)
RECIPE=$REPO/shared/containers/x86_64-cuda/idrobolab
IMAGE=${IMAGE:-ghcr.io/idrobolab/idrobolab}
TAG=${TAG:-$(cat "$RECIPE/VERSION" 2>/dev/null)-rc}

# --- preconditions --------------------------------------------------------------------
[ -f "$RECIPE/Dockerfile" ] || { echo "ERROR: no recipe at $RECIPE" >&2; exit 1; }
[ -d "${CODE_DIR:-}" ] || { echo "ERROR: CODE_DIR='${CODE_DIR:-}' is not a directory: set it to the directory holding the source clones" >&2; exit 1; }
command -v podman-hpc >/dev/null || { echo "ERROR: podman-hpc not on PATH" >&2; exit 1; }
# Two builds would push the same tag: one at a time.
if [ "$(squeue --me -h -t R -n "$SLURM_JOB_NAME" | wc -l)" -gt 1 ]; then
    echo "ERROR: another $SLURM_JOB_NAME job is running; it pushes the same tag" >&2; exit 1
fi
stamp "node $(hostname), recipe $RECIPE at $(git -C "$REPO" rev-parse --short HEAD)"

# The build downloads base images, apt packages, source tarballs and wheels.
net_ok=1
for url in https://registry-1.docker.io/v2/ https://nvcr.io/v2/ https://ghcr.io/v2/ \
           https://pypi.org/simple/ https://download.pytorch.org/whl/ https://github.com/; do
    if curl -sS -m 20 -o /dev/null "$url"; then echo "reachable: $url"
    else echo "NOT reachable: $url"; net_ok=0; fi
done
[ "$net_ok" = 1 ] || { echo "ERROR: this node cannot reach every download source" >&2; exit 1; }
podman-hpc info --format '{{.Store.GraphRoot}}' || { echo "ERROR: podman-hpc does not start here" >&2; exit 1; }
[ "${PREFLIGHT_ONLY:-0}" = 1 ] && { stamp "preflight passed"; exit 0; }

# --- stage, build, push, migrate ------------------------------------------------------
WORK=$(mktemp -d /tmp/build-idrobolab.XXXXXX) && trap 'rm -rf "$WORK"' EXIT
git clone -q --depth 1 "file://$REPO" "$WORK/idrobolab-env" || { echo "ERROR: cannot clone $REPO to $WORK" >&2; exit 1; }
RECIPE=$WORK/idrobolab-env/shared/containers/x86_64-cuda/idrobolab
stamp "staging the build context in $RECIPE"
(cd "$RECIPE" && CODE_DIR=$CODE_DIR ./prepare_build_context.sh) || { echo "ERROR: staging failed" >&2; exit 1; }

stamp "building and pushing ${IMAGE}:${TAG}"
# Each line gets the time (UTC), so the log gives every build step's duration.
(cd "$RECIPE" && ENGINE=podman-hpc IMAGE=$IMAGE TAG=$TAG ./publish.sh) 2>&1 \
    | awk '{ print strftime("%T", systime(), 1), $0; fflush() }'
publish_status=${PIPESTATUS[0]}
stamp "publish.sh exited with $publish_status"

# Migrate whatever was built, also when the push failed, so the image outlives the job.
if podman-hpc image exists "${IMAGE}:${TAG}"; then
    stamp "migrating ${IMAGE}:${TAG} to the squash store"
    echo "CPUs: node $(nproc), container $(podman-hpc run --rm "${IMAGE}:${TAG}" nproc | tail -1)"
    podman-hpc migrate "${IMAGE}:${TAG}"
    migrate_status=$?
    podman-hpc images --digests "${IMAGE}"
else
    echo "no image ${IMAGE}:${TAG} was built"; migrate_status=1
fi
stamp "done: publish $publish_status, migrate $migrate_status"
[ "$publish_status" = 0 ] && [ "$migrate_status" = 0 ]
