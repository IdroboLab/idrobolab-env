#!/bin/bash
# Build the idrobolab image (shared/containers/x86_64-cuda/idrobolab) on half a Perlmutter
# CPU node with podman-hpc: stage the build context, run publish.sh (build, sources image, push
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
# Half a CPU node on the shared QOS (128 logical CPUs, about 1.9 GB of memory each), at half the
# charge of a full node: most build steps (downloads, configure, pip, layer commits, the
# compression for the push) use few cores. /tmp is memory on a compute node and counts against
# the job's memory; podman-hpc's store and the staged build context are there. The job samples
# its memory every second into <job name>_<job id>.mem.tsv beside its log and prints the peaks at
# the end. It refuses to start while another of your jobs named build-* runs.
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
# clone is on CFS. A release-candidate build (LAMMPS ctest included) took 1:16 h on half a node,
# two stages at a time (2026-12-24, pushed and migrated), and 1:25 h on a full node, one stage at
# a time (2026-12-21), so the time limit is 3 h. Its unreclaimable memory peaked at 139 GiB of
# the job's 238 GiB, in the builder stage's LAMMPS build and ctest, after the QE stage had ended.
#
#SBATCH --job-name=build-idrobolab
#SBATCH --account=<project>   # <- replace, or pass sbatch -A "$NERSC_PROJECT" (README.md)
#SBATCH --constraint=cpu
#SBATCH --qos=shared
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=128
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
# One image build at a time: two builds of one image push the same tag, and two shared jobs
# can land on one node, where podman-hpc names its store (/tmp/<user>_hpc) per user.
if [ "$(squeue --me -h -t R -o %j | grep -c '^build-')" -gt 1 ]; then
    echo "ERROR: another of your build-* jobs is running; run one image build at a time" >&2; exit 1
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

# --- memory ---------------------------------------------------------------------------
# What the job needs is its cgroup's unreclaimable memory: anonymous pages, shmem, which holds
# its pages in /tmp (memory on a compute node), and, under cgroup v2, unreclaimable kernel
# memory. The total also holds page cache, which the kernel reclaims under the limit. Every
# second both are sampled with /tmp's fill and the RSS of this user's processes outside the job's
# cgroup (nonzero: processes the cgroup misses, or the user's other jobs on this node); the
# peaks are printed at the end.
cg= v=
while IFS=: read -r _ ctrl path; do
    case "$path" in */job_"$SLURM_JOB_ID"|*/job_"$SLURM_JOB_ID"/*) ;; *) continue ;; esac
    d=${path%/job_"$SLURM_JOB_ID"*}/job_$SLURM_JOB_ID
    if [ -z "$ctrl" ] && [ -r "/sys/fs/cgroup$d/memory.stat" ]; then
        cg=/sys/fs/cgroup$d v=2
    elif [[ ,$ctrl, == *,memory,* ]] && [ -r "/sys/fs/cgroup/memory$d/memory.stat" ]; then
        cg=/sys/fs/cgroup/memory$d v=1
    fi
done < /proc/self/cgroup
if [ "$v" = 1 ]; then cur=memory.usage_in_bytes keys='total_rss total_shmem' peakf=memory.max_usage_in_bytes limf=memory.limit_in_bytes
else cur=memory.current keys='anon shmem slab_unreclaimable pagetables kernel_stack' peakf=memory.peak limf=memory.max; fi
echo "job memory: cgroup v${v:-? (not found)}, limit $(cat "$cg/$limf" 2>/dev/null || echo unknown) bytes"
mem_sample() {
    local out
    out=$(pgrep -u "$(id -u)" | sed 's|.*|/proc/&/cgroup|' | xargs -r grep -Ls "/job_$SLURM_JOB_ID/" \
          | sed 's|/cgroup$|/status|' | xargs -r cat 2>/dev/null | awk '$1 == "VmRSS:" { s += $2 } END { print s * 1024 }')
    printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%T)" \
        "$(awk -v k="$keys" 'BEGIN { split(k, a, " "); for (i in a) w[a[i]] } $1 in w { s += $2 } END { print s }' "$cg/memory.stat" 2>/dev/null || echo NA)" \
        "$(cat "$cg/$cur" 2>/dev/null || echo NA)" "$(df -B1 --output=used /tmp | tail -1 | tr -d ' ')" "${out:-0}"
}
memlog=$SLURM_SUBMIT_DIR/${SLURM_JOB_NAME}_${SLURM_JOB_ID}.mem.tsv
printf 'time\tunreclaimable\ttotal\ttmp_used\trss_outside_job\n' > "$memlog"
while :; do mem_sample; sleep 1; done >> "$memlog" &
sampler=$!

# --- stage, build, push, migrate ------------------------------------------------------
WORK=$(mktemp -d /tmp/build-idrobolab.XXXXXX) && trap 'kill "$sampler" 2>/dev/null; rm -rf "$WORK"' EXIT
git clone -q --depth 1 "file://$REPO" "$WORK/idrobolab-env" || { echo "ERROR: cannot clone $REPO to $WORK" >&2; exit 1; }
RECIPE=$WORK/idrobolab-env/shared/containers/x86_64-cuda/idrobolab
stamp "staging the build context in $RECIPE"
(cd "$RECIPE" && CODE_DIR=$CODE_DIR ./prepare_build_context.sh) || { echo "ERROR: staging failed" >&2; exit 1; }

stamp "building and pushing ${IMAGE}:${TAG}"
# Each line gets the time (UTC), so the log gives every build step's duration. Lines are cut
# at 1000 characters: a failing nvcc quotes each error's source and caret lines, up to
# kilobytes long, and a mass failure writes millions of them to this log in the submit
# directory.
(cd "$RECIPE" && ENGINE=podman-hpc IMAGE=$IMAGE TAG=$TAG ./publish.sh) 2>&1 \
    | awk '{ print strftime("%T", systime(), 1), substr($0, 1, 1000); fflush() }'
publish_status=${PIPESTATUS[0]}
stamp "publish.sh exited with $publish_status"

# Migrate whatever was built, also when the push failed, so the image outlives the job.
if podman-hpc image exists "${IMAGE}:${TAG}"; then
    stamp "migrating ${IMAGE}:${TAG} to the squash store"
    echo "CPUs: job $(nproc), container $(podman-hpc run --rm "${IMAGE}:${TAG}" env -u OMP_NUM_THREADS nproc | tail -1)"
    podman-hpc migrate "${IMAGE}:${TAG}"
    migrate_status=$?
    podman-hpc images --digests "${IMAGE}"
else
    echo "no image ${IMAGE}:${TAG} was built"; migrate_status=1
fi
kill "$sampler" 2>/dev/null
awk -F'\t' 'NR > 1 { for (i = 2; i <= 5; i++) if ($i ~ /^[0-9]+$/ && (!(i in t) || $i + 0 > m[i])) { m[i] = $i + 0; t[i] = $1 } }
    function peak(i) { return (i in t) ? sprintf("%.1f GiB at %s", m[i] / 2^30, t[i]) : "NA" }
    END { print "memory peaks (1 s samples): unreclaimable " peak(2) ", total with page cache " peak(3) \
                ", /tmp " peak(4) ", RSS outside the job cgroup " peak(5) }' "$memlog"
if [ -r "$cg/$peakf" ]; then awk '{ printf "kernel peak of the total (page cache included): %.1f GiB\n", $1 / 2^30 }' "$cg/$peakf"
else echo "no kernel peak counter"; fi
stamp "done: publish $publish_status, migrate $migrate_status"
[ "$publish_status" = 0 ] && [ "$migrate_status" = 0 ]
