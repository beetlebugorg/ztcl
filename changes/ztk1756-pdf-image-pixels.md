<!-- area: Modules -->
`ztcl.pdf.display.imagePixels` gives the RGBA pixels of an image of a
PDF page, with the color spaces of the display list, the `Decode`
array, image masks, and a soft mask of the same size. A DCT image
comes back as its JPEG bytes. The canvas of ztk draws the images of a
page with it (ztk#1756).
