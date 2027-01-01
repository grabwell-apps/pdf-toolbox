# Third-party notices

The app is built on Apple's own frameworks (AppKit, SwiftUI, PDFKit, Core Graphics, Core Image, Vision,
AVFoundation, ImageKit). Text recognition and black-and-white (JBIG2) compression link these open-source libraries,
built from source by `scripts/build-tesseract.sh`:

| Library | Version | Licence | Source |
|---|---|---|---|
| Tesseract | 5.5.3 | Apache-2.0 | https://github.com/tesseract-ocr/tesseract |
| Leptonica | 1.87.0 | BSD-2-Clause | http://www.leptonica.org |
| jbig2enc | 0.32 | Apache-2.0 | https://github.com/agl/jbig2enc |

Their licence texts are in `Vendor/LICENSE-*.txt` and ship inside the app (`Contents/Resources/Licenses`), shown in
Help › Acknowledgements. Language data for Tesseract (tessdata, Apache-2.0) is downloaded on request, not bundled.
No GPL code is ever included.
