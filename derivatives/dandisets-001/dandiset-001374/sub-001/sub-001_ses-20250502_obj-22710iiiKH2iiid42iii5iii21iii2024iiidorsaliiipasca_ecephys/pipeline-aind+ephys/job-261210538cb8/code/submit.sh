#!/bin/bash
#SBATCH --job-name=dc-AIND-Ephys-Pipeline
#SBATCH --output=/orcd/data/dandi/001/dandi-compute/processing/prepare-job-_2ion48_/001697/derivatives/dandisets-001/dandiset-001374/sub-001/sub-001_ses-20250502_obj-22710iiiKH2iiid42iii5iii21iii2024iiidorsaliiipasca_ecephys/pipeline-aind+ephys/job-261210538cb8/logs/job-%j_slurm.log
#SBATCH --mem=1GB
#SBATCH --cpus-per-task 1
#SBATCH --partition=mit_preemptable
#SBATCH --time=48:00:00
#SBATCH --signal=B:USR1@600
#SBATCH --requeue

# A crash must not leave a core dump in the capsule, where the upload would pick it up. Nextflow
# runs from the capsule's logs/ folder, and every file there is uploaded.
ulimit -c 0

NWB_FILE_PATH="/orcd/data/dandi/001/s3dandiarchive/blobs/6b3/dab/6b3dabeb-da68-45dd-9b3f-b7a88c1bcde0"
DATA_PATH="/orcd/data/dandi/001/dandi-compute/work/job-261210538cb8/input"

RESULTS_PATH="/orcd/data/dandi/001/dandi-compute/processing/prepare-job-_2ion48_/001697/derivatives/dandisets-001/dandiset-001374/sub-001/sub-001_ses-20250502_obj-22710iiiKH2iiid42iii5iii21iii2024iiidorsaliiipasca_ecephys/pipeline-aind+ephys/job-261210538cb8/intermediate"
WORKDIR="/orcd/data/dandi/001/dandi-compute/work/job-261210538cb8"
NXF_APPTAINER_CACHEDIR="/orcd/data/dandi/001/dandi-compute/work/apptainer_cache"

source /etc/profile.d/modules.sh
module load miniforge
module load apptainer

conda activate /orcd/data/dandi/001/environments/name-nextflow_version-25+10+4_python-3+13_environment

# Ensure the correct version of AIND pipeline is used
git -C "/orcd/data/dandi/001/dandi-compute/aind-ephys-pipeline" checkout 1.5.3

# Need to ensure latest DANDI-CLI version is always used, otherwise upload of logs may not be possible at the end
pip install -U dandi

# Run nextflow from a unique per-job directory so each job gets its own
# isolated .nextflow/ (history + cache) and they don't fight over file locks.
RUNDIR="/orcd/data/dandi/001/dandi-compute/processing/prepare-job-_2ion48_/001697/derivatives/dandisets-001/dandiset-001374/sub-001/sub-001_ses-20250502_obj-22710iiiKH2iiid42iii5iii21iii2024iiidorsaliiipasca_ecephys/pipeline-aind+ephys/job-261210538cb8/logs"
cd "$RUNDIR"

# From release 1.5.0 the pipeline checks the job dispatch arguments against its parameters schema,
# which has no `--nwb-files`. Instead it reads the one `.nwb` file in its input folder, so the blob,
# which has no suffix, is linked into one. The containers reach the blob through the config's bind of
# its partition. The link is made once, so a requeued run resumes on an unchanged input.
if [ ! -L "$DATA_PATH/6b3dabeb-da68-45dd-9b3f-b7a88c1bcde0.nwb" ]; then
    mkdir -p "$DATA_PATH"
    ln -s "$NWB_FILE_PATH" "$DATA_PATH/6b3dabeb-da68-45dd-9b3f-b7a88c1bcde0.nwb"
fi

# The steps Nextflow submits queue and run inside this job's time limit. When the limit is
# near, SLURM sends USR1 (`--signal` above). When it stops the job early (preemption,
# `scancel`), it sends TERM. Either way Nextflow is stopped, which cancels the steps it
# submitted. Nextflow gets up to five of the ten minutes of the warning to cancel its steps,
# but only seconds after TERM, where the grace period may be short.
#
# A run cut off by its time limit or by preemption is requeued rather than failed, up to
# MAX_REQUEUES times. Its work directory is kept, so the requeued run resumes from the steps
# already finished. Inside a dispatch array the requeue targets the array task, which keeps its
# IDs and so finds its own claim again. Nothing is uploaded, since any file under logs/ marks
# the capsule failed. Past the cap, or when SLURM refuses the requeue, the logs are uploaded so
# the capsule reads as failed rather than stalled. A TERM that is not a preemption, such as
# `scancel`, fails the capsule the same way.
MAX_REQUEUES=6
REQUEUE_EXIT_STATUS=75
if [ -n "${SLURM_ARRAY_JOB_ID:-}" ]; then
    SLURM_TASK_ID="${SLURM_ARRAY_JOB_ID}_${SLURM_ARRAY_TASK_ID}"
else
    SLURM_TASK_ID="${SLURM_JOB_ID:-}"
fi

stop_nextflow() {
    kill -TERM "$NEXTFLOW_PID" 2>/dev/null || true
    for _ in $(seq "$1"); do
        kill -0 "$NEXTFLOW_PID" 2>/dev/null || break
        sleep 1
    done
    rm -rf "$RESULTS_PATH"  # Partial results must not be uploaded as derivatives
}

upload_logs_and_fail() {
    cd "$(dirname "$RESULTS_PATH")"
    dandi upload --validation skip
    exit 1
}

requeues_left() {
    [ -n "$SLURM_TASK_ID" ] && [ "${SLURM_RESTART_COUNT:-0}" -lt "$MAX_REQUEUES" ]
}

# SLURM marks a preemption on the job before the grace period starts. When it requeues the job
# straight away instead, the job already reads as requeued or pending.
slurm_job_field() {
    scontrol show job -o "$SLURM_TASK_ID" 2>/dev/null | grep -o "\b$1=[^ ]*" | head -n 1 | cut -d= -f2
}

on_time_limit_warning() {
    trap '' USR1 TERM
    if requeues_left; then
        echo "=== Time limit is near; stopping nextflow and requeueing (restart ${SLURM_RESTART_COUNT:-0} of at most ${MAX_REQUEUES}) ==="
        stop_nextflow 300
        if scontrol requeue "$SLURM_TASK_ID"; then
            echo "=== Requeued ${SLURM_TASK_ID}; the next run resumes from the finished steps ==="
            exit "$REQUEUE_EXIT_STATUS"
        fi
        echo "=== SLURM refused to requeue ${SLURM_TASK_ID}; uploading logs ==="
    else
        echo "=== Time limit is near and no requeue is left; stopping nextflow and uploading logs ==="
        stop_nextflow 300
    fi
    upload_logs_and_fail
}

on_stop() {
    trap '' USR1 TERM
    local job_state preempt_time
    job_state=$(slurm_job_field JobState)
    preempt_time=$(slurm_job_field PreemptTime)
    if [ "$job_state" = "REQUEUED" ] || [ "$job_state" = "PENDING" ]; then
        if requeues_left; then
            echo "=== Requeued by SLURM; stopping nextflow ==="
            stop_nextflow 10
            exit "$REQUEUE_EXIT_STATUS"
        fi
    elif [ -n "$preempt_time" ] && [ "$preempt_time" != "None" ] && [ "$preempt_time" != "Unknown" ]; then
        if requeues_left; then
            echo "=== Preempted; stopping nextflow and requeueing (restart ${SLURM_RESTART_COUNT:-0} of at most ${MAX_REQUEUES}) ==="
            stop_nextflow 10
            if scontrol requeue "$SLURM_TASK_ID"; then
                exit "$REQUEUE_EXIT_STATUS"
            fi
            echo "=== SLURM refused to requeue ${SLURM_TASK_ID}; uploading logs ==="
            upload_logs_and_fail
        fi
    fi
    echo "=== Stopped by SLURM; stopping nextflow and uploading logs ==="
    stop_nextflow 10
    upload_logs_and_fail
}
trap on_time_limit_warning USR1
trap on_stop TERM

# The pipeline and its config are written for the first Nextflow syntax parser, which the
# releases from 26.04 replace by default with a stricter one.
DATA_PATH="$DATA_PATH" RESULTS_PATH="$RESULTS_PATH" NXF_APPTAINER_CACHEDIR="$NXF_APPTAINER_CACHEDIR" NXF_SYNTAX_PARSER=v1 nextflow \
    -C "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-_2ion48_/001697/derivatives/dandisets-001/dandiset-001374/sub-001/sub-001_ses-20250502_obj-22710iiiKH2iiid42iii5iii21iii2024iiidorsaliiipasca_ecephys/pipeline-aind+ephys/job-261210538cb8/code/name-mit+engaging_revision-12.config" \
    -log "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-_2ion48_/001697/derivatives/dandisets-001/dandiset-001374/sub-001/sub-001_ses-20250502_obj-22710iiiKH2iiid42iii5iii21iii2024iiidorsaliiipasca_ecephys/pipeline-aind+ephys/job-261210538cb8/logs/nextflow.log" \
    run "/orcd/data/dandi/001/dandi-compute/aind-ephys-pipeline/pipeline/main.nf" \
    -resume \
    -work-dir "$WORKDIR" \
    --params_file "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-_2ion48_/001697/derivatives/dandisets-001/dandiset-001374/sub-001/sub-001_ses-20250502_obj-22710iiiKH2iiid42iii5iii21iii2024iiidorsaliiipasca_ecephys/pipeline-aind+ephys/job-261210538cb8/code/name-lupin_version-1+5+3.json" &
NEXTFLOW_PID=$!
wait "$NEXTFLOW_PID"
NEXTFLOW_EXIT_STATUS=$?
trap - USR1 TERM

echo "=== Directory tree of \$RESULTS_PATH after nextflow run ==="
tree "$RESULTS_PATH" || find "$RESULTS_PATH" -print
echo "=== End of directory tree ==="

# A step that failed for good makes Nextflow exit non-zero, and whatever the other steps wrote
# is partial. Nothing goes under derivatives/, so the capsule reads as failed. The Nextflow
# reports go into logs/, since the trace names the failed step, and the partial outputs into
# logs/intermediate/ for debugging. A requeued run's earlier partial outputs are replaced.
if [ "$NEXTFLOW_EXIT_STATUS" -ne 0 ]; then
    echo "=== nextflow exited with status $NEXTFLOW_EXIT_STATUS; uploading logs and partial outputs ==="
    CAPSULE_LOGS="$(dirname "$RESULTS_PATH")/logs"
    if [ -d "$RESULTS_PATH/nextflow" ]; then
        mv "$RESULTS_PATH"/nextflow/* "$CAPSULE_LOGS/"
        rmdir "$RESULTS_PATH/nextflow"
    fi
    if [ -f "$RESULTS_PATH/provenance.json" ]; then mv "$RESULTS_PATH/provenance.json" "$CAPSULE_LOGS/"; fi
    rm -rf "$CAPSULE_LOGS/intermediate"
    mv "$RESULTS_PATH" "$CAPSULE_LOGS/intermediate"
    cd "$(dirname "$RESULTS_PATH")"
    dandi upload --validation skip
    exit "$NEXTFLOW_EXIT_STATUS"
fi

# A folder a requeued run already moved is replaced, since `mv` would otherwise nest the new
# one inside it. A step that failed or was skipped leaves its folder or file out, so each is
# moved only when present.
move_output() {
    if [ -e "$1" ]; then
        mkdir -p "$2"
        rm -rf "$2/$(basename "$1")"
        mv "$1" "$2/"
    fi
}

cd $RESULTS_PATH
move_output nwb ../derivatives
move_output postprocessed ../derivatives
# The trees are kept whole, since recordings with several probes or shanks reuse file names
# in their own per-stream subfolders. `quality_control.json` refers to its plots as
# `quality_control/{stream}/{plot}`, so it sits beside that folder.
move_output quality_control ../derivatives
move_output quality_control.json ../derivatives
# Without FIGPACK_API_KEY the run leaves no `visualization/` or `visualization_output.json`.
# An earlier run's are cleared rather than kept beside this run's outputs.
rm -rf ../derivatives/visualization
# TODO: remove once an AIND pipeline release no longer leaves empty visualization output
# without Figpack links (https://github.com/dandi-compute/aind-ephys-results-collector/pull/1).
rmdir visualization 2>/dev/null
move_output visualization ../derivatives
move_output visualization_output.json ../derivatives/visualization
mv nextflow/* ../logs/
# From release 1.5.0: the step commits, container tag and effective parameters of this run
if [ -f provenance.json ]; then mv provenance.json ../logs/; fi
cd ..
rm -rf $RESULTS_PATH  # Clean up intermediate values

dandi upload --validation skip  # Dandiset is valid if ignoring NWBI issues from copied files (BIDS part is valid)
echo "prepare-job-_2ion48_" >> /orcd/data/dandi/001/dandi-compute/processing/done.txt
