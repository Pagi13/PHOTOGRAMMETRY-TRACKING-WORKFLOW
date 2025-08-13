#!/bin/bash

# ================================================================
#  BASH SCRIPT FOR AUTOMATED PHOTOGRAMMETRY TRACKING WORKFLOW
#  By polyfjord - https://youtube.com/polyfjord
#  Adapted for macOS
# ================================================================
#  USAGE
#    • Run this script from terminal: ./photogrammetry_workflow.sh
#    • Frames are extracted, features matched, and a sparse
#      reconstruction is produced automatically.  
#    • Videos that have already been processed are skipped on
#      subsequent runs.
#
#  PURPOSE
#    This is a fully automated photogrammetry tracker for turning
#    videos into COLMAP sparse models with robust error handling,
#    clean directory setup, and clear ✖ / ✔ logging.
#
#  FOLDER LAYOUT (all folders sit side-by-side):
#    01 COLMAP   – Not needed (COLMAP installed via Homebrew)
#                   The script uses system-installed COLMAP.
#
#    02 VIDEOS   – Put your input video files (.mp4, .mov, …) here.
#                   All framerates and aspect ratios are supported.
#
#    03 FFMPEG   – Install FFmpeg via Homebrew or download static build
#                   and place ffmpeg binary here.
#
#    04 SCENES   – The script creates one sub-folder per video
#                   containing extracted frames, the COLMAP
#                   database, sparse model, and TXT export.
#
#    05 SCRIPTS  – This bash script lives here.
#
# ================================================================

# ---------- Resolve top-level folder (one up from this script) -----
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOP_DIR="$(dirname "$SCRIPT_DIR")"

# ---------- Key paths -------------------------------------------
COLMAP_DIR="$TOP_DIR/01 COLMAP"
VIDEOS_DIR="$TOP_DIR/02 VIDEOS"
FFMPEG_DIR="$TOP_DIR/03 FFMPEG"
SCENES_DIR="$TOP_DIR/04 SCENES"

# ---------- Locate ffmpeg -----------------------------------
if [ -f "$FFMPEG_DIR/ffmpeg" ]; then
    FFMPEG="$FFMPEG_DIR/ffmpeg"
elif [ -f "$FFMPEG_DIR/bin/ffmpeg" ]; then
    FFMPEG="$FFMPEG_DIR/bin/ffmpeg"
elif command -v ffmpeg >/dev/null 2>&1; then
    FFMPEG="ffmpeg"
else
    echo "[ERROR] ffmpeg not found. Please install via Homebrew: brew install ffmpeg"
    echo "   or place ffmpeg binary in: $FFMPEG_DIR"
    exit 1
fi

# ---------- Locate colmap ------------------------------------
if command -v colmap >/dev/null 2>&1; then
    COLMAP="colmap"
    echo "[INFO] COLMAP found: $(which colmap)"
else
    echo "[ERROR] colmap not found. Please install via: brew install colmap"
    exit 1
fi

# Detect M1 chip and GPU support
if [[ $(uname -m) == "arm64" ]]; then
    echo "[INFO] Detected Apple Silicon (M1/M2) - GPU acceleration enabled"
    GPU_FLAG="--SiftExtraction.use_gpu 1"
else
    echo "[INFO] Detected Intel Mac - using CPU only"
    GPU_FLAG="--SiftExtraction.use_gpu 0"
fi

# Function to process a single video
process_video() {
    local video="$1"
    local num="$2"
    local tot="$3"
    
    # Get base name and extension
    local base=$(basename "$video")
    local base_name="${base%.*}"
    local ext="${base##*.}"
    
    echo
    echo "[$num/$tot] === Processing \"$base\" ==="
    
    # -------- Directory layout for this scene -----------------------
    local scene="$SCENES_DIR/$base_name"
    local img_dir="$scene/images"
    local sparse_dir="$scene/sparse"
    
    # -------- Skip if already reconstructed -------------------------
    if [ -d "$scene" ]; then
        echo "        ↻ Skipping \"$base_name\" – already reconstructed."
        return
    fi
    
    # Clean slate ----------------------------------------------------
    mkdir -p "$img_dir"
    mkdir -p "$sparse_dir"
    
    # -------- 1) Extract every frame --------------------------------
    echo "        [1/4] Extracting frames …"
    "$FFMPEG" -loglevel error -stats -i "$video" -qscale:v 2 \
        "$img_dir/frame_%06d.jpg"
    
    if [ $? -ne 0 ]; then
        echo "        ✖ FFmpeg failed – skipping \"$base_name\"."
        return
    fi
    
    # Check at least one frame exists
    if [ ! "$(ls -A "$img_dir"/*.jpg 2>/dev/null)" ]; then
        echo "        ✖ No frames extracted – skipping \"$base_name\"."
        return
    fi
    
    # -------- 2) Feature extraction ---------------------------------
    echo "        [2/4] COLMAP feature_extractor …"
    "$COLMAP" feature_extractor \
        --database_path "$scene/database.db" \
        --image_path    "$img_dir" \
        --ImageReader.single_camera 1 \
        $GPU_FLAG \
        --SiftExtraction.max_image_size 4096
    
    if [ $? -ne 0 ]; then
        echo "        ✖ feature_extractor failed – skipping \"$base_name\"."
        return
    fi
    
    # -------- 3) Sequential matching --------------------------------
    echo "        [3/4] COLMAP sequential_matcher …"
    "$COLMAP" sequential_matcher \
        --database_path "$scene/database.db" \
        --SequentialMatching.overlap 15
    
    if [ $? -ne 0 ]; then
        echo "        ✖ sequential_matcher failed – skipping \"$base_name\"."
        return
    fi
    
    # -------- 4) Sparse reconstruction ------------------------------
    echo "        [4/4] COLMAP mapper …"
    "$COLMAP" mapper \
        --database_path "$scene/database.db" \
        --image_path    "$img_dir" \
        --output_path   "$sparse_dir" \
        --Mapper.num_threads $(sysctl -n hw.ncpu)
    
    if [ $? -ne 0 ]; then
        echo "        ✖ mapper failed – skipping \"$base_name\"."
        return
    fi
    
    # -------- Export best model to TXT ------------------------------
    if [ -d "$sparse_dir/0" ]; then
        "$COLMAP" model_converter \
            --input_path  "$sparse_dir/0" \
            --output_path "$sparse_dir" \
            --output_type TXT >/dev/null
    fi
    
    echo "        ✔ Finished \"$base_name\"  ($num/$tot)"
}

# ---------- Ensure required folders exist ------------------------
if [ ! -d "$VIDEOS_DIR" ]; then
    echo "[ERROR] Input folder missing: $VIDEOS_DIR"
    exit 1
fi

if [ ! -d "$SCENES_DIR" ]; then
    mkdir -p "$SCENES_DIR"
fi

# ---------- Count videos for progress bar ------------------------
TOTAL=$(find "$VIDEOS_DIR" -maxdepth 1 -type f \( -iname "*.mp4" -o -iname "*.mov" -o -iname "*.avi" -o -iname "*.mkv" \) | wc -l | tr -d ' ')

if [ "$TOTAL" -eq 0 ]; then
    echo "[INFO] No video files found in: $VIDEOS_DIR"
    exit 0
fi

echo "=============================================================="
echo " Starting COLMAP on $TOTAL video(s) …"
echo "=============================================================="

# ---------- Process each video -----------------------------------
IDX=0

for video in "$VIDEOS_DIR"/*; do
    if [ -f "$video" ]; then
        # Check if it's a video file (case insensitive)
        filename=$(basename "$video")
        if [[ "$filename" =~ \.(mp4|mov|avi|mkv)$ ]] || [[ "$filename" =~ \.(MP4|MOV|AVI|MKV)$ ]]; then
            ((IDX++))
            process_video "$video" "$IDX" "$TOTAL"
        fi
    fi
done

echo "--------------------------------------------------------------"
echo " All jobs finished – results are in: $SCENES_DIR"
echo "--------------------------------------------------------------"
