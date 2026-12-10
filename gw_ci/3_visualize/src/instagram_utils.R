#' Build and save a 4:5 Instagram groundwater PNG for one date
#'
#' Reads existing background and foreground images, adds the title and legend,
#' and saves the formatted Instagram frame.
#'
#' @param gw_bkgd_img Path for background webp image.
#' @param gw_frgd_img Path for foreground webp image.
#' @param date Date for which the groundwater image was generated.
#' @param legend_path Path to legend image.
#' @param viz_cfg Instagram visualization configuration.
#' @param title_legend_pos List with `title` (x, y) and `legend` (x, y, width)
#'   positions, as fractions of canvas width/height.
#' @param area_name Name of area being plotted (e.g., "CONUS_OCONUS").
#' @param output_template Filename template used to build output path.
#'
#' @return Character string path to saved PNG.
plot_gw_instagram_png <- function(
  gw_bkgd_img,
  gw_frgd_img,
  date,
  legend_path,
  viz_cfg,
  title_legend_pos,
  area_name,
  output_template
) {
  date_val <- as.character(date)
  out_path <- sprintf(
    output_template,
    "instagram",
    area_name,
    date_val
  )

  message(sprintf(
    "Building Instagram image from %s & %s to make %s",
    gw_bkgd_img,
    gw_frgd_img,
    out_path
  ))

  if (!dir.exists(dirname(out_path))) {
    dir.create(dirname(out_path), recursive = TRUE)
  }

  # read in webp images
  bkgd_img <- magick::image_read(gw_bkgd_img)
  frgd_img <- magick::image_read(gw_frgd_img)

  legend_img <- magick::image_read(
    rsvg::rsvg_png(legend_path, width = 2000)
  )

  # Load fonts
  # For font use approach outlined here: # https://yjunechoe.github.io/posts/2021-06-24-setting-up-and-debugging-custom-fonts/
  # CHECK IF HAVE FONT IN SYSTEM
  system_fonts <- systemfonts::system_fonts() |> pull(family)
  if (!viz_cfg[["plot_font"]] %in% system_fonts) {
    stop(
      "You must install the Source Sans 3 font to your system. Download all variants of the font from https://fonts.google.com/specimen/Source+Sans+3?query=source+sans"
    )
  }

  # get all font styles
  font_hoist(viz_cfg[["plot_font"]], silent = TRUE)

  # build plot
  p <- ggdraw(
    ylim = c(0, 1),
    xlim = c(0, 1)
  ) +
    # background image
    draw_image(bkgd_img, x = 0, y = 0, width = 1, height = 1) +
    # foreground image
    draw_image(frgd_img, x = 0, y = 0, width = 1, height = 1) +
    # Add date | title above map, left-justified
    draw_label(
      paste0(format(date, "%b %d, %Y"), " | Groundwater Conditions"),
      x = title_legend_pos[["title"]][["x"]],
      y = title_legend_pos[["title"]][["y"]],
      hjust = 0,
      vjust = 1,
      fontfamily = viz_cfg[["date_font"]],
      color = viz_cfg[["date_font_color"]],
      size = viz_cfg[["date_font_size"]]
    ) +
    # Legend, beside the CONUS label
    draw_image(
      legend_img,
      x = title_legend_pos[["legend"]][["x"]],
      y = title_legend_pos[["legend"]][["y"]],
      width = title_legend_pos[["legend"]][["width"]],
      height = 0.1,
      hjust = 1,
      vjust = 1,
      halign = 1,
      valign = 1
    )

  ggsave(
    filename = out_path,
    plot = p,
    width = viz_cfg$desktop_width,
    height = viz_cfg$desktop_height,
    dpi = viz_cfg$dpi,
    units = viz_cfg$units,
    bg = viz_cfg$bg_col
  )

  return(out_path)
}
