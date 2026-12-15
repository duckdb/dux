// GDI+'s flat interface, as much of it as the charts and the map are drawn with. The system's own header for it
// (gdiplus.h) is C++; these are the same functions of gdiplus.dll, declared for C (and so for Swift).
// Handles are opaque; every function returns GDI+'s status (0 is Ok).
#ifndef CWINGRAPHICS_H
#define CWINGRAPHICS_H
#if defined(_WIN32)
#include <stdint.h>

typedef struct GpGraphics GpGraphics;
typedef struct GpBrush GpBrush;
typedef struct GpPen GpPen;
typedef struct GpPath GpPath;
typedef struct GpFontFamily GpFontFamily;
typedef struct GpFont GpFont;
typedef struct GpStringFormat GpStringFormat;
typedef struct GpImage GpImage;

typedef struct { uint32_t GdiplusVersion; void *DebugEventCallback; int SuppressBackgroundThread; int SuppressExternalCodecs; } DuxGdiplusStartupInput;
typedef struct { float X, Y, Width, Height; } DuxRectF;
typedef struct { float X, Y; } DuxPointF;

int __stdcall GdiplusStartup(uintptr_t *token, const DuxGdiplusStartupInput *input, void *output);
void __stdcall GdiplusShutdown(uintptr_t token);

int __stdcall GdipCreateFromHDC(void *hdc, GpGraphics **graphics);
int __stdcall GdipDeleteGraphics(GpGraphics *graphics);
int __stdcall GdipSetSmoothingMode(GpGraphics *graphics, int mode);
int __stdcall GdipSetTextRenderingHint(GpGraphics *graphics, int hint);
int __stdcall GdipSetPixelOffsetMode(GpGraphics *graphics, int mode);
int __stdcall GdipSaveGraphics(GpGraphics *graphics, uint32_t *state);
int __stdcall GdipRestoreGraphics(GpGraphics *graphics, uint32_t state);
int __stdcall GdipTranslateWorldTransform(GpGraphics *graphics, float dx, float dy, int order);
int __stdcall GdipRotateWorldTransform(GpGraphics *graphics, float angle, int order);
int __stdcall GdipScaleWorldTransform(GpGraphics *graphics, float sx, float sy, int order);
int __stdcall GdipSetClipRect(GpGraphics *graphics, float x, float y, float width, float height, int combineMode);
int __stdcall GdipResetClip(GpGraphics *graphics);

int __stdcall GdipCreateSolidFill(uint32_t argb, GpBrush **brush);
int __stdcall GdipCreateLineBrush(const DuxPointF *point1, const DuxPointF *point2, uint32_t color1, uint32_t color2, int wrapMode, GpBrush **brush);
int __stdcall GdipSetLinePresetBlend(GpBrush *brush, const uint32_t *colors, const float *positions, int count);
int __stdcall GdipDeleteBrush(GpBrush *brush);

int __stdcall GdipCreatePen1(uint32_t argb, float width, int unit, GpPen **pen);
int __stdcall GdipSetPenDashArray(GpPen *pen, const float *dash, int count);
int __stdcall GdipSetPenLineCap197819(GpPen *pen, int startCap, int endCap, int dashCap);
int __stdcall GdipSetPenLineJoin(GpPen *pen, int join);
int __stdcall GdipSetPenMiterLimit(GpPen *pen, float limit);
int __stdcall GdipDeletePen(GpPen *pen);

int __stdcall GdipCreatePath(int fillMode, GpPath **path);
int __stdcall GdipDeletePath(GpPath *path);
int __stdcall GdipStartPathFigure(GpPath *path);
int __stdcall GdipClosePathFigure(GpPath *path);
int __stdcall GdipSetPathFillMode(GpPath *path, int fillMode);
int __stdcall GdipAddPathLine(GpPath *path, float x1, float y1, float x2, float y2);
int __stdcall GdipAddPathLine2(GpPath *path, const DuxPointF *points, int count);
int __stdcall GdipAddPathString(GpPath *path, const uint16_t *text, int length, const GpFontFamily *family, int style, float emSize, const DuxRectF *layout, const GpStringFormat *format);
int __stdcall GdipAddPathBezier(GpPath *path, float x1, float y1, float x2, float y2, float x3, float y3, float x4, float y4);
int __stdcall GdipAddPathEllipse(GpPath *path, float x, float y, float width, float height);
int __stdcall GdipAddPathRectangle(GpPath *path, float x, float y, float width, float height);
int __stdcall GdipAddPathArc(GpPath *path, float x, float y, float width, float height, float startAngle, float sweepAngle);
int __stdcall GdipGetPathWorldBounds(GpPath *path, DuxRectF *bounds, const void *matrix, const GpPen *pen);
int __stdcall GdipFillPath(GpGraphics *graphics, GpBrush *brush, GpPath *path);
int __stdcall GdipDrawPath(GpGraphics *graphics, GpPen *pen, GpPath *path);
int __stdcall GdipFillRectangle(GpGraphics *graphics, GpBrush *brush, float x, float y, float width, float height);
int __stdcall GdipFillEllipse(GpGraphics *graphics, GpBrush *brush, float x, float y, float width, float height);
int __stdcall GdipDrawEllipse(GpGraphics *graphics, GpPen *pen, float x, float y, float width, float height);

int __stdcall GdipCreateFontFamilyFromName(const uint16_t *name, void *collection, GpFontFamily **family);
int __stdcall GdipDeleteFontFamily(GpFontFamily *family);
int __stdcall GdipCreateFont(const GpFontFamily *family, float emSize, int style, int unit, GpFont **font);
int __stdcall GdipDeleteFont(GpFont *font);
int __stdcall GdipGetCellAscent(const GpFontFamily *family, int style, uint16_t *ascent);
int __stdcall GdipGetEmHeight(const GpFontFamily *family, int style, uint16_t *height);
int __stdcall GdipStringFormatGetGenericTypographic(GpStringFormat **format);
int __stdcall GdipCloneStringFormat(const GpStringFormat *format, GpStringFormat **clone);
int __stdcall GdipSetStringFormatFlags(GpStringFormat *format, int flags);
int __stdcall GdipDeleteStringFormat(GpStringFormat *format);
int __stdcall GdipDrawString(GpGraphics *graphics, const uint16_t *text, int length, const GpFont *font, const DuxRectF *layout, const GpStringFormat *format, const GpBrush *brush);
int __stdcall GdipMeasureString(GpGraphics *graphics, const uint16_t *text, int length, const GpFont *font, const DuxRectF *layout, const GpStringFormat *format, DuxRectF *bounds, int *codepoints, int *lines);

int __stdcall GdipCreateBitmapFromScan0(int width, int height, int stride, int format, void *scan0, GpImage **bitmap);
int __stdcall GdipGetImageGraphicsContext(GpImage *image, GpGraphics **graphics);
int __stdcall GdipGraphicsClear(GpGraphics *graphics, uint32_t argb);
int __stdcall GdipSaveImageToFile(GpImage *image, const uint16_t *file, const void *encoder, const void *parameters);
int __stdcall GdipLoadImageFromFile(const uint16_t *file, GpImage **image);
int __stdcall GdipDisposeImage(GpImage *image);
int __stdcall GdipDrawImageRect(GpGraphics *graphics, GpImage *image, float x, float y, float width, float height);
int __stdcall GdipCreateHICONFromBitmap(GpImage *bitmap, void **icon);
#endif
#endif
