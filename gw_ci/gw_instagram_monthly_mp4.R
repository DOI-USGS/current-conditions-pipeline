# =============================================================================
# Instagram (4:5) monthly groundwater conditions animation
# -----------------------------------------------------------------------------
# Builds one frame per day for a given month from the daily groundwater
# categorization parquets on S3, then stitches them into an Instagram-ready
# 1080 x 1350 mp4.
#
# HOW TO RUN
#   1. Open gw_ci/gw_ci.Rproj (working directory must be gw_ci/)
#   2. Edit `set_month` below (MM_YYYY)
#   3. Set `preview_only <- TRUE` to render a single test frame, check it,
#      then set to FALSE and source the whole script.
#
# OUTPUTS (in 3_visualize/out/instagram/<YYYY-MM>/)
#   data/ raw + processed daily parquets and map layers
#   frames/ one png per day (3240 x 4050)
#   gw-instagram-<YYYY-MM>.mp4
# =============================================================================

# ---- 0. USER SETTINGS -------------------------------------------------------

set_month <- "10_2026" # MM_YYYY
preview_only <- FALSE # TRUE = render first day only, no mp4

days_per_sec <- 4 # animation speed (daily frames shown per second)
end_hold_sec <- 2 # seconds to hold on the last day
video_width <- 1080 # Instagram 4:5 portrait
video_height <- video_width * 5/4

# ---- 1. SETUP ---------------------------------------------------------------

stopifnot(
  "Run this script from the gw_ci/ directory (open gw_ci.Rproj)" =
    file.exists("_targets.R")
)

suppressPackageStartupMessages({
  library(targets)
  library(tidyverse)
  library(sf)
  library(cowplot)
  library(ggforce)
  library(ggfx)
  library(magick)
  library(av)
  library(arrow)
  library(sfarrow)
})

# Pipeline functions we reuse
source("1_fetch/src/download_utils.R") # download_gw_file()
source("2_process/src/process_gw_data.R") # process_and_write_gw()
source("3_visualize/src/mapping_utils.R") # plot_gw_image()
source("3_visualize/src/landscape_condensed.R") # generate_landscape_condensed()

# Dates in the month (never past yesterday)
month_start <- lubridate::my(set_month)
month_end <- min(
  lubridate::ceiling_date(month_start, "month") - 1,
  Sys.Date() - 1
)
month_dates <- seq.Date(month_start, month_end, by = "day")
month_label <- format(month_start, "%Y-%m")

# Output folders
out_dir <- file.path("3_visualize/out/instagram", month_label)
data_dir <- file.path(out_dir, "data")
frames_dir <- file.path(out_dir, "frames")
walk(c(data_dir, frames_dir), dir.create, recursive = TRUE, showWarnings = FALSE)

message(sprintf(
  "Building Instagram animation for %s (%s days)",
  month_label, length(month_dates)
))

# ---- 2. PIPELINE CONFIG (colors, fonts, scales, map geometry) ---------------
# Pulled from the gw_ci targets 

config_targets <- c(
  "p0_s3_prod_URL",
  "p0_parquet_coverage_path",
  "p0_remote_parquet_file_template",
  "p0_viz_gw_pal",
  "p0_viz_config_df",
  "p0_gw_binned_scales",
  "p0_area_info_df",
  "p0_desktop_leg_path",
  "p0_desktop_leg_out_path",
  "p2_state_lookup",
  "p2_areas_sf_high_simp_list",
  "p2_areas_high_simp_extents_df"
)

# Build any config targets missing from the store
missing_targets <- setdiff(config_targets, tar_meta(fields = name)$name)
if (length(missing_targets) > 0) {
  message("Building missing config targets: ", paste(missing_targets, collapse = ", "))
  rlang::inject(tar_make(names = any_of(!!missing_targets)))
}

s3_url <- tar_read(p0_s3_prod_URL)
coverage_path <- tar_read(p0_parquet_coverage_path)
daily_template <- tar_read(p0_remote_parquet_file_template)
gw_pal <- tar_read(p0_viz_gw_pal)
viz_cfg <- tar_read(p0_viz_config_df)
scale_cfg <- tar_read(p0_gw_binned_scales)
area_info_df <- tar_read(p0_area_info_df)
legend_url <- tar_read(p0_desktop_leg_path)
legend_path <- tar_read(p0_desktop_leg_out_path)
state_lookup <- tar_read(p2_state_lookup)
areas_sf <- tar_read(p2_areas_sf_high_simp_list)
areas_extents <- tar_read(p2_areas_high_simp_extents_df)

if (!file.exists(legend_path)) {
  download.file(legend_url, legend_path, quiet = TRUE)
}

# ---- 3. INSTAGRAM 4:5 LAYOUT ------------------------------------------------
# Frames are rendered at 3x Instagram size and scaled down to
# 1080 x 1350 when the mp4 is encoded.

ig_width <- video_width * 3 # 3240 px
ig_height <- video_height * 3 # 4050 px

# Swap the canvas size into the pipeline viz config. plot_gw_image() and
# generate_landscape_condensed() read the canvas size from `desktop_*`.
ig_viz_cfg <- viz_cfg |>
  mutate(
    desktop_width = ig_width,
    desktop_height = ig_height,
    date_font_size = 30
  )

# Where each area sits on the canvas, as fractions of width/height measured
# from the bottom-left corner. CONUS across the top, AK bottom-left, GU/MP in a
# narrow column, and HI, PR/VI, AS stacked in a right-hand column.
ig_placement <- list(
  CONUS = c(x = 0.010, y = 0.390, width = 0.980, height = 0.555),
  AK = c(x = 0.000, y = 0.020, width = 0.575, height = 0.330),
  HI = c(x = 0.725, y = 0.195, width = 0.285, height = 0.185),
  PR_VI = c(x = 0.725, y = 0.070, width = 0.285, height = 0.125),
  GU_MP = c(x = 0.575, y = 0.020, width = 0.150, height = 0.360),
  AS = c(x = 0.725, y = 0.005, width = 0.285, height = 0.065)
)

# AK is shown larger than the website's 0.5x so it fills the lower left 
ig_scale_factors <- c(CONUS = 1, AK = 0.75, HI = 2, PR_VI = 2, GU_MP = 2, AS = 2)

ig_area_info_df <- area_info_df |>
  mutate(
    placement_params = ig_placement[name],
    scale_factor = unname(ig_scale_factors[name]),
    # Wrap the long PR/VI label onto two lines so it fits the right column
    full_name = if_else(name == "PR_VI", list("Puerto Rico &\nU.S. Virgin Islands"), full_name)
  )

# Title / legend positions (legend sits beside the CONUS label, over Canada)
title_pos <- c(x = 0.020, y = 0.985)
legend_pos <- c(x = 0.870, y = 0.945, width = 1667 / ig_width) # 1667 = original legend width

# ---- 4. FETCH DAILY DATA ----------------------------------------------------

# Coverage = every site the pipeline monitors. 
gw_coverage <- arrow::read_parquet(paste0(s3_url, coverage_path))
n_covered <- gw_coverage |>
  filter(has_coverage %in% TRUE, preferred %in% TRUE) |>
  nrow()

# Download each day's categorization parquet
fetch_day <- function(date) {
  remote_key <- sprintf(daily_template, date)
  outfile <- file.path(data_dir, basename(remote_key))
  if (file.exists(outfile)) return(outfile)
  tryCatch(
    download_gw_file(remote_key, url_prefix = s3_url, outfile = outfile),
    error = function(e) {
      message("No data on S3 for ", date, " - skipping")
      if (file.exists(outfile)) unlink(outfile)
      NA_character_
    }
  )
}

dates_to_build <- if (preview_only) month_dates[1] else month_dates

daily_files <- tibble(date = dates_to_build) |>
  mutate(raw_parquet = map_chr(date, fetch_day)) |>
  filter(!is.na(raw_parquet))

if (nrow(daily_files) == 0) stop("No daily parquets found for ", month_label)

# ---- 5. PROCESS DAILY DATA --------------------------------------------------

daily_files <- daily_files |>
  mutate(
    clean_parquet = map2_chr(raw_parquet, date, function(raw, d) {
      process_and_write_gw(
        gw_conditions = raw,
        scales = scale_cfg,
        output_file = file.path(data_dir, sprintf("clean_%s.parquet", d))
      )
    }),
    n_sites = map_int(clean_parquet, function(f) {
      sum(!is.na(arrow::read_parquet(f, col_select = "per_bin")$per_bin))
    })
  )

message(sprintf(
  "Categorized sites per day: %s - %s (of %s covered sites)",
  min(daily_files$n_sites), max(daily_files$n_sites), n_covered
))

# ---- 6. MAP LAYERS ----------------------------------------------------------
# Background is drawn once.
# Foreground (gw symbols) is drawn per day. Both are transparent webps.

plot_ig_layer <- function(gw_parquet_file, date, layer_mode, out_file) {
  plot_gw_image(
    gw_parquet_file = gw_parquet_file,
    date = date,
    area_name = "CONUS_OCONUS",
    area_info_df = ig_area_info_df,
    area_sf = areas_sf,
    extent_info = areas_extents,
    palette = gw_pal,
    viz_cfg = ig_viz_cfg,
    scale_cfg = scale_cfg,
    state_lookup = state_lookup,
    locator_map_png = NULL,
    image_screen_type = "desktop",
    layer_mode = layer_mode,
    output_format = "webp",
    transparent_bg = TRUE,
    output_template = out_file
  )
}

bkgd_webp <- plot_ig_layer(
  gw_parquet_file = NA_character_,
  date = month_start,
  layer_mode = "background",
  out_file = file.path(data_dir, "ig-background.webp")
)

daily_files <- daily_files |>
  mutate(fgd_webp = map2_chr(clean_parquet, date, function(f, d) {
    plot_ig_layer(
      gw_parquet_file = f,
      date = d,
      layer_mode = "foreground",
      out_file = file.path(data_dir, sprintf("ig-foreground-%s.webp", d))
    )
  }))

# ---- 7. COMPOSE FRAMES (map + title + legend) -------------------------------

legend_img <- magick::image_read(rsvg::rsvg_png(legend_path, width = 2000))
bkgd_img <- magick::image_read(bkgd_webp)

compose_ig_frame <- function(fgd_webp, date, out_png) {
  p <- ggdraw(xlim = c(0, 1), ylim = c(0, 1)) +
    draw_image(bkgd_img, x = 0, y = 0, width = 1, height = 1) +
    draw_image(magick::image_read(fgd_webp), x = 0, y = 0, width = 1, height = 1) +
    # Title, e.g. "Oct 01, 2026 | Groundwater Conditions"
    draw_label(
      paste0(format(date, "%b %d, %Y"), " | Groundwater Conditions"),
      x = title_pos[["x"]],
      y = title_pos[["y"]],
      hjust = 0,
      vjust = 1,
      fontfamily = ig_viz_cfg$date_font,
      color = ig_viz_cfg$date_font_color,
      size = ig_viz_cfg$date_font_size
    ) +
    draw_image(
      legend_img,
      x = legend_pos[["x"]],
      y = legend_pos[["y"]],
      width = legend_pos[["width"]],
      height = 0.1,
      hjust = 1,
      vjust = 1,
      halign = 1,
      valign = 1
    )

  ggsave(
    out_png,
    p,
    width = ig_width,
    height = ig_height,
    units = "px",
    dpi = ig_viz_cfg$dpi,
    bg = ig_viz_cfg$bg_col
  )
  out_png
}

daily_files <- daily_files |>
  mutate(frame_png = map2_chr(fgd_webp, date, function(f, d) {
    message("Composing frame for ", d)
    compose_ig_frame(f, d, file.path(frames_dir, sprintf("gw-ig-%s.png", d)))
  }))

# ---- 8. ENCODE MP4 ----------------------------------------------------------

if (preview_only) {
  message("Preview frame saved to: ", daily_files$frame_png[1])
  message("Set preview_only <- FALSE to build the full month + mp4.")
} else {
  movie_fps <- viz_cfg$movie_fps # 24 fps, same as pipeline
  frame_reps <- round(movie_fps / days_per_sec) # repeats per daily frame
  end_reps <- round(movie_fps * end_hold_sec)

  frames <- c(
    rep(daily_files$frame_png, each = frame_reps),
    rep(tail(daily_files$frame_png, 1), end_reps)
  )

  mp4_path <- file.path(out_dir, sprintf("gw-instagram-%s.mp4", month_label))

  # Instagram wants 1080 x 1350, yuv420p
  av::av_encode_video(
    input = frames,
    output = mp4_path,
    framerate = movie_fps,
    vfilter = sprintf("scale=%s:%s:flags=lanczos,format=yuv420p", video_width, video_height)
  )

  message("Video saved to: ", mp4_path)
}
