//! Text recognition with Apple's Vision framework. It runs on the device,
//! so nothing leaves the machine.

use image::RgbaImage;

/// The text in `image`, one line per recognised block, or `None` if there is none.
/// Blocking: call it off the main thread.
#[cfg(target_os = "macos")]
pub fn recognise(image: &RgbaImage) -> Option<String> {
    use objc2::AnyThread;
    use objc2::rc::autoreleasepool;
    use objc2_foundation::{NSArray, NSData, NSDictionary};
    use objc2_vision::{
        VNImageRequestHandler, VNRecognizeTextRequest, VNRequest, VNRequestTextRecognitionLevel,
    };

    // Vision reads encoded images directly, which spares building a CGImage by hand.
    let mut png = Vec::new();
    image
        .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
        .ok()?;

    // Vision autoreleases its results; without a pool they would leak on a worker thread.
    autoreleasepool(|_| {
        let handler = VNImageRequestHandler::initWithData_options(
            VNImageRequestHandler::alloc(),
            &NSData::with_bytes(&png),
            &NSDictionary::new(),
        );
        let request = VNRecognizeTextRequest::new();
        request.setRecognitionLevel(VNRequestTextRecognitionLevel::Accurate);
        request.setUsesLanguageCorrection(true);
        let as_request: &VNRequest = &request;
        handler
            .performRequests_error(&NSArray::from_slice(&[as_request]))
            .inspect_err(|e| eprintln!("text recognition failed: {e}"))
            .ok()?;

        let lines: Vec<String> = request
            .results()?
            .iter()
            .filter_map(|observation| observation.topCandidates(1).firstObject())
            .map(|text| text.string().to_string())
            .collect();
        (!lines.is_empty()).then(|| lines.join("\n"))
    })
}

#[cfg(not(target_os = "macos"))]
pub fn recognise(_: &RgbaImage) -> Option<String> {
    eprintln!("text recognition is only available on macOS");
    None
}

#[cfg(all(test, target_os = "macos"))]
mod tests {
    #[test]
    fn reads_back_rendered_text() {
        let card = crate::gfx::text_card("Pinch reads this line", 2.0, false);
        let text = super::recognise(&card).expect("text was recognised");
        assert!(text.contains("Pinch reads this line"), "got {text:?}");
    }
}
