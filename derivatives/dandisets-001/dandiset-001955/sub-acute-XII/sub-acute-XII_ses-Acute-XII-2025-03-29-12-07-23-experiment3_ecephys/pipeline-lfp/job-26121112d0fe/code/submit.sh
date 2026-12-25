#!/bin/bash
#SBATCH --job-name=dc-LFP
#SBATCH --output=/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe/logs/job-%j_slurm.log
#SBATCH --mem=16GB
#SBATCH --cpus-per-task=1
#SBATCH --partition=mit_preemptable
#SBATCH --time=48:00:00

# A crash must not leave a core dump in the capsule, where the upload would pick it up.
ulimit -c 0

# Every step runs inside the LFP image with Apptainer, the upload included. Nothing is taken from an
# environment on the cluster. Every capsule of a version runs the same image, kept in the shared cache.
IMAGE_FILE_PATH="/orcd/data/dandi/001/dandi-compute/work/apptainer_cache/ghcr.io-dandi-compute-dandi-compute-lfp-v0.13.17.img"
# The input is a blob in the cluster's mirror of the archive, outside the capsule, so both blob
# partitions are bound into the container.
BIND_PATHS="/orcd/data/dandi/001:/orcd/data/dandi/001,/orcd/data/dandi/002:/orcd/data/dandi/002"
# --cleanenv keeps the job's environment out of the container. Apptainer still passes on the
# variables prefixed with APPTAINERENV_, which is how the upload gets its token. The DANDI CLI only
# offers --allow-any-path, which a capsule's logs need, when DANDI_DEVEL is set, so that is passed too.
if [ -n "${DANDI_API_KEY:-}" ]; then
    export APPTAINERENV_DANDI_API_KEY="$DANDI_API_KEY"
fi
export APPTAINERENV_DANDI_DEVEL=1

run_in_image() {
    apptainer exec --cleanenv --bind "$BIND_PATHS" "$IMAGE_FILE_PATH" "$@"
}

# The capsule is uploaded however this script ends. A failure at any step, setup included, then
# leaves the capsule's logs on the archive, so it reads as failed rather than stalled. The upload runs
# from the image when it is in place. When the image could not be pulled, or its upload fails, the
# DANDI CLI of the job's own environment uploads instead. That is the CLI the array task fetched the
# capsule with. Any file under the capsule's derivatives/ marks it successful, so a failed run's
# partial output is removed first. The upload carries on through a second TERM, which the array task
# passes on as well.
upload_capsule() {
    local run_status=$?
    trap - EXIT
    trap '' TERM
    set +e
    if [ "$run_status" -ne 0 ]; then
        echo "=== The run ended with status ${run_status}; uploading its logs ==="
        rm -rf "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe/derivatives/nwb/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_desc-lfp_ecephys.nwb"
    fi
    cd "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe"
    # The archive refuses empty files, such as the log of a run that printed nothing, and one refusal
    # fails the whole upload.
    find "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe/logs" -type f -empty -delete
    local upload_status=1
    if [ -f "$IMAGE_FILE_PATH" ] && command -v apptainer > /dev/null; then
        run_in_image dandi upload --allow-any-path --validation skip
        upload_status=$?
        if [ "$upload_status" -ne 0 ]; then
            echo "=== The upload from the image ended with status ${upload_status} ==="
        fi
    else
        echo "=== The image is not at ${IMAGE_FILE_PATH} ==="
    fi
    if [ "$upload_status" -ne 0 ]; then
        if command -v dandi > /dev/null; then
            echo "=== Uploading with the DANDI CLI of the job's environment ==="
            DANDI_DEVEL=1 dandi upload --allow-any-path --validation skip
            upload_status=$?
        else
            echo "=== No DANDI CLI is on PATH, so the capsule cannot be uploaded ==="
        fi
    fi
    if [ "$run_status" -ne 0 ]; then
        exit "$run_status"
    fi
    if [ "$upload_status" -ne 0 ]; then
        exit "$upload_status"
    fi
    echo "prepare-job-cs6gytxy" >> /orcd/data/dandi/001/dandi-compute/processing/done.txt
}
trap upload_capsule EXIT
# SLURM stops the job with TERM (preemption, `scancel`). Without this the upload would see the
# status of the last command to finish, which can be zero.
trap 'exit 143' TERM

set -eo pipefail

source /etc/profile.d/modules.sh
module load apptainer

# Unset variables are only an error from here, since the script sourced above may read some.
set -u

# The image is pulled under a name of its own and then moved into place, so no capsule ever runs a
# partial image. Capsules that start together all pull it. Only the first one's copy is kept, since
# replacing the image under a capsule that already runs it can kill that capsule with a bus error.
if [ ! -f "$IMAGE_FILE_PATH" ]; then
    mkdir -p "$(dirname "$IMAGE_FILE_PATH")"
    PARTIAL_IMAGE_FILE_PATH="${IMAGE_FILE_PATH}.partial-${SLURM_JOB_ID:-$$}"
    if ! apptainer pull --disable-cache "$PARTIAL_IMAGE_FILE_PATH" "docker://ghcr.io/dandi-compute/dandi-compute-lfp:v0.13.17"; then
        rm -f "$PARTIAL_IMAGE_FILE_PATH"
        echo "=== Unable to pull ghcr.io/dandi-compute/dandi-compute-lfp:v0.13.17. Is that tag published to the registry? ==="
        exit 1
    fi
    mv -n "$PARTIAL_IMAGE_FILE_PATH" "$IMAGE_FILE_PATH" 2> /dev/null || [ -f "$IMAGE_FILE_PATH" ]
    rm -f "$PARTIAL_IMAGE_FILE_PATH"
fi

cd "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe"
mkdir -p "$(dirname "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe/derivatives/nwb/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_desc-lfp_ecephys.nwb")"

# The input is a valid NWB file even though it has no .nwb suffix. duct runs inside the container
# around the pipeline to record its resource usage. It keeps the logs of a run that fails at once,
# which it would otherwise delete, and replaces those of an earlier attempt, which it would otherwise
# refuse to start over.
run_in_image \
    duct --fail-time 0 --clobber --output-prefix "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe/logs/duct_" \
        python -m dandi_compute_code.lfp_pipeline \
            --input "/orcd/data/dandi/002/s3dandiarchive/blobs/cdd/072/cdd072ee-4720-4713-a7af-0279b37abc22" \
            --output "/orcd/data/dandi/001/dandi-compute/processing/prepare-job-cs6gytxy/001697/derivatives/dandisets-001/dandiset-001955/sub-acute-XII/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_ecephys/pipeline-lfp/job-26121112d0fe/derivatives/nwb/sub-acute-XII_ses-Acute-XII-2025-03-29-12-07-23-experiment3_desc-lfp_ecephys.nwb" \
            --params "default"
