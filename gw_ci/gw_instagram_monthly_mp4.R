# =============================================================================
# Instagram (4:5) monthly groundwater conditions animation
# -----------------------------------------------------------------------------
# Stitches the daily Instagram frames built by the gw_ci pipeline
# (gw-instagram-CONUS_OCONUS-YYYY-MM-DD.png) into a 1080 x 1350 mp4 for one
# calendar month, and records it in gw_instagram_videos.csv.
#
# HOW TO RUN (from the repository root)
#   pixi run Rscript gw_ci/gw_instagram_monthly_mp4.R          # last month
#   pixi run Rscript gw_ci/gw_instagram_monthly_mp4.R 11_2026  # MM_YYYY
#
# OUTPUTS (in artifacts/)
#   gw-instagram-<YYYY-MM>.mp4
#   gw_instagram_videos.csv
# =============================================================================

library(dplyr)
library(lubridate)
library(readr)
library(purrr)
library(tibble)

# ---- 0. SETTINGS ------------------------------------------------------------

# Month to encode (MM_YYYY), defaults to last month
args <- commandArgs(trailingOnly = TRUE)
if (length(args) > 0) {
  month_start <- lubridate::my(args[[1]])
} else {
  month_start <- lubridate::floor_date(Sys.Date(), "month") %m-% months(1)
}
month_end <- lubridate::ceiling_date(month_start, "month") - 1
stopifnot(month_end < Sys.Date())
month_label <- format(month_start, "%Y-%m")

days_per_sec <- 4 # animation speed (daily frames shown per second)
end_hold_sec <- 2 # seconds to hold on the last day
movie_fps <- 24 # same as p0_viz_config_df$movie_fps
video_width <- 1080 # Instagram 4:5 portrait
video_height <- video_width * 5 / 4

url_begin <- "https://dfi09q69oy2jm.cloudfront.net/visualizations/"
gw_path <- "current_conditions/groundwater/"
ig_image_type <- "instagram_CONUS_OCONUS_image_file"

out_dir <- "artifacts"
mp4_path <- file.path(out_dir, sprintf("gw-instagram-%s.mp4", month_label))
videos_csv_path <- file.path(out_dir, "gw_instagram_videos.csv")

message(sprintf("Building Instagram animation for %s", month_label))

# ---- 1. FIND FRAMES ---------------------------------------------------------
# The gw metadata file tracks which daily Instagram frames exist on S3

metadata <- readr::read_csv(
  paste0(url_begin, gw_path, "metadata/gw_file_metadata.csv"),
  col_types = cols(.default = "c")
) |>
  mutate(date = lubridate::as_date(date))

if (!ig_image_type %in% names(metadata)) {
  stop("gw_file_metadata.csv is not tracking Instagram frames yet")
}

frames_df <- tibble(
  date = seq.Date(month_start, month_end, by = "day")
) |>
  left_join(select(metadata, date, frame_key = all_of(ig_image_type)), by = "date")

# Fail rather than post a video with missing days
missing_dates <- frames_df |>
  filter(is.na(frame_key)) |>
  pull(date)
if (length(missing_dates) > 0) {
  stop(
    "Missing Instagram frames for ", month_label, ": ",
    paste(missing_dates, collapse = ", ")
  )
}

# ---- 2. DOWNLOAD FRAMES -----------------------------------------------------

frames_dir <- file.path(tempdir(), "gw_instagram_frames")
dir.create(frames_dir, showWarnings = FALSE)

frames_df <- frames_df |>
  mutate(local_file = file.path(frames_dir, basename(frame_key)))

purrr::walk2(frames_df$frame_key, frames_df$local_file, function(key, outfile) {
  download.file(paste0(url_begin, key), outfile, mode = "wb", quiet = TRUE)
})

# ---- 3. ENCODE MP4 ----------------------------------------------------------

dir.create(out_dir, showWarnings = FALSE)

frame_reps <- round(movie_fps / days_per_sec) # repeats per daily frame
end_reps <- round(movie_fps * end_hold_sec)

frames <- c(
  rep(frames_df$local_file, each = frame_reps),
  rep(tail(frames_df$local_file, 1), end_reps)
)

# Instagram wants 1080 x 1350, yuv420p
av::av_encode_video(
  input = frames,
  output = mp4_path,
  framerate = movie_fps,
  vfilter = sprintf("scale=%s:%s:flags=lanczos,format=yuv420p", video_width, video_height)
)

unlink(frames_dir, recursive = TRUE)
message("Video saved to: ", mp4_path)

# ---- 4. UPDATE VIDEO METADATA -----------------------------------------------
# One row per calendar month; re-running a month replaces its row

new_row <- tibble(
  month = month_label,
  mp4_key = paste0(gw_path, "videos/instagram/", basename(mp4_path)),
  n_days = nrow(frames_df),
  created = format(
    lubridate::with_tz(Sys.time(), "America/New_York"),
    "%Y-%m-%d %H:%M %Z"
  )
)

existing_videos <- tryCatch(
  readr::read_csv(
    paste0(url_begin, gw_path, "metadata/gw_instagram_videos.csv"),
    col_types = cols(.default = "c")
  ),
  # File won't exist before the first video is made
  error = function(e) tibble()
)

if (nrow(existing_videos) > 0) {
  existing_videos <- existing_videos |>
    filter(month != month_label) |>
    mutate(n_days = as.integer(n_days))
}

existing_videos |>
  bind_rows(new_row) |>
  arrange(month) |>
  readr::write_csv(videos_csv_path)

message("Video metadata saved to: ", videos_csv_path)
