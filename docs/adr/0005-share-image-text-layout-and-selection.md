# Keep image selection independent of visible views

A drag can cross image margins and text boxes. Glossa uses one text storage per pane, with a container for each piece in reading order. The translated pane shares TextKit layout settings with the renderer so bold text and CJK line breaks stay aligned with the bitmap.

Transcript rows can disappear while scrolling, and a translation can arrive before a selected paragraph. Glossa tracks UTF-16 ranges relative to the selected pieces or rows within one column. Capture Text can also carry ranges between the canvas and transcript because its original text and paragraph separators stay fixed.
