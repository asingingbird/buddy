import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// [path]'s text with every run of white space made one space, so a
/// sentence reads the same however its lines wrap.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// The owner's answers of 2026-11-27 on the builders' choices page, as the
/// guides, the privacy pages and DESIGN.md say them.
void main() {
  // ORIG-SHARE B: "the attachment is added / uploaded by user, we just
  // accept, we do not take the responsibility to remove the sensitive data,
  // leave that to user".
  group('ORIG-SHARE B: shared pages take photos as stored', () {
    const said = {
      'website/content/en/tools/chat.md':
          'Photos go in as they are stored, with the details they hold, such '
          'as where and when a photo was taken and with which camera: Buddy '
          'removes nothing, so whoever opens the file can read them; check '
          'the photos before you share it. A picture whose file is gone, or '
          'that no browser can show, is left out: the web page and the PDF '
          'show *Picture left out* in its place.',
      'website/content/zh/tools/chat.md':
          '照片按保存时的原样放入，其中的信息也一并保留，例如拍摄地点、时间和所用的相机：'
          'Buddy 不会移除任何内容，打开文件的人都能读到这些信息，因此分享前请检查这些照片。'
          '文件已不在、或浏览器无法显示的图片不会被分享：网页和 PDF 在它的位置显示*已略去图片*。',
      'website/content/en/tools/draw.md':
          'Reference pictures go in as they are stored, with the details they '
          'hold, such as where and when a photo was taken; Buddy removes '
          'nothing, so check them before you share.',
      'website/content/zh/tools/draw.md':
          '参考图片按保存时的原样放入，其中的信息也一并保留，例如照片的拍摄地点和时间；'
          'Buddy 不会移除任何内容，因此分享前请检查这些图片。',
      'website/content/en/privacy.md':
          'A web page or PDF you make with **Share** holds the photos of the '
          'turns you check as they are stored, with the same details: Buddy '
          'removes nothing from them, so anyone who opens the file can read '
          'where and when a photo was taken. Check them before you share the '
          'file.',
      'website/content/zh/privacy.md':
          '用**分享**生成的网页或 PDF 会按保存时的原样放入你勾选的轮次中的照片，其中的信息也一并保留：'
          'Buddy 不会从中移除任何内容，打开文件的人都能读到照片的拍摄地点和时间。分享前请检查这些照片。',
      'PRIVACY.md':
          'A web page or PDF made with Share holds the photos of the turns you '
          'check as they are stored, with the same details: Buddy removes '
          'nothing from them, so anyone who opens the file can read where and '
          'when a photo was taken. Check them before you share the file.',
      'DESIGN.md':
          'Shared pages and their PDFs take each picture as it is stored, its '
          'details with it, the same rule (owner, 2026-11-27, ORIG-SHARE B: '
          '"the attachment is added / uploaded by user, we just accept, we do '
          'not take the responsibility to remove the sensitive data, leave '
          'that to user")',
    };

    for (final MapEntry(key: path, value: text) in said.entries) {
      test(path, () => expect(_prose(path), contains(text)));
    }

    test('no page still says Share removes a photo\'s details', () {
      const stale = [
        'photos lose their location data',
        "can't remove the hidden details from",
        '照片中的位置信息也会被去除',
        '无法移除其中隐藏信息',
        "Shared pages and their PDFs still lose a picture's details",
        "can't clean of hidden details",
      ];
      for (final path in said.keys) {
        for (final phrase in stale) {
          expect(_prose(path), isNot(contains(phrase)), reason: path);
        }
      }
    });
  });

  // ORIG-C2PA A chose what the copier left out; since the owner's later
  // answer of the same day a remade JPEG carries nothing of its original,
  // C2PA record included, and the copier is no longer called.
  test('ORIG-C2PA A: DESIGN.md says a remade JPEG carries no C2PA record, '
      'and names the copier ORIG-C2PA A shaped as unused', () {
    final design = _prose('DESIGN.md');
    expect(
      design,
      contains(
        'No EXIF (place, time, camera, the orientation tag), XMP, IPTC, '
        'comment, C2PA record, PNG text or other chunk goes with it',
      ),
    );
    expect(
      design,
      contains(
        'ORIG-C2PA A and ORIG-DROPS A chose what it left out) is no longer '
        'called and stays, with its tests, for the owner to remove.',
      ),
    );
    expect(design, isNot(contains("Photoshop's, C2PA's,")));
  });

  group('ORIG-PICKER C: phones take the original photos', () {
    const said = {
      'website/content/en/tools/chat.md':
          'On a phone, Buddy gets the photo itself from the photo library or '
          'the camera, not a smaller copy, so one within those limits goes with '
          'its details; a '
          'HEIC photo, as iPhones save them, becomes a JPEG the same way, '
          'without its details.',
      'website/content/zh/tools/chat.md':
          '在手机上，Buddy 从相册或相机拿到的是照片本身，而不是缩小的副本，因此不超过上述限制的照片会连同其中的信息一起发送；'
          'HEIC 照片（iPhone 保存的格式）也会以同样方式转为 JPEG，且不带其中的信息。',
      // Within the limits only (DOC-AA29): a larger photo is made again
      // without these details.
      'website/content/en/privacy.md':
          'On a phone, Chat and the Workshop get the photo itself from the '
          'photo library or the camera, so one within those limits goes with '
          "these details; a photo in a format Buddy can't read, such as HEIC, "
          'becomes a JPEG of at most 2048 px on the phone, without them.',
      'website/content/zh/privacy.md':
          '在手机上，聊天和工坊从相册或相机拿到的是照片本身，因此不超过上述限制的照片会带有这些信息；'
          'Buddy 无法读取的格式（例如 HEIC）的照片会在手机上转为最长边不超过 2048 像素的 JPEG，不带这些信息。',
      'PRIVACY.md':
          'On a phone, Chat and the agent Workshop take the photo itself from '
          'the photo library or the camera, so one within those limits goes '
          'with these details; a photo in a format Buddy cannot read, such as '
          'HEIC, is made a JPEG of at most 2048 pixels on the device, which '
          'carries none of them.',
      'DESIGN.md':
          'On a phone Chat and the Workshop take the original photo, not the '
          "picker's copy of at most 2048 px, and treat it as a computer does "
          '(owner, 2026-11-27, ORIG-PICKER C)',
    };
    for (final MapEntry(key: path, value: text) in said.entries) {
      test(path, () => expect(_prose(path), contains(text)));
    }

    test('no page still says a phone sends the picker\'s copy', () {
      const stale = [
        'first make a copy of at most',
        'hand over a copy of at most 2048 px',
        '相册和相机会先生成最长边不超过 2048 像素的副本',
        '相册和相机会先为聊天和工坊生成',
      ];
      for (final path in said.keys) {
        for (final phrase in stale) {
          expect(_prose(path), isNot(contains(phrase)), reason: path);
        }
      }
    });
  });

  // The owner, 2026-11-27: "when a photo Buddy can't read itself and turned
  // into Buddy's own 2048 px JPEG by the phone, we should not copy anything
  // to that photo. the rule is we should not edit the attachment, just add
  // what's handed to us."
  group('a picture Buddy makes again carries nothing of its original', () {
    const said = {
      'DESIGN.md':
          'is made a JPEG of at most 2048 px that carries nothing copied from '
          'the original (owner, 2026-11-27: "when a photo Buddy can\'t read '
          "itself and turned into Buddy's own 2048 px JPEG by the phone, we "
          'should not copy anything to that photo. the rule is we should not '
          'edit the attachment, just add what\'s handed to us")',
      'PRIVACY.md':
          'To send a photo with its details, attach a JPEG, PNG or WebP photo '
          'of at most 2048 pixels and 3.75 MB.',
      'website/content/en/privacy.md':
          'To send a photo with its details, attach a JPEG, PNG or WebP photo '
          'of at most 2048 px and 3.75 MB.',
      'website/content/zh/privacy.md':
          '要连同这些信息发送照片，请添加最长边不超过 2048 像素且不超过 3.75 MB 的 JPEG、PNG 或 WebP 照片。',
      'website/content/en/tools/chat.md':
          'without its details, such as where and when it was taken and with '
          'which camera; to send a photo with them, attach a JPEG, PNG or '
          'WebP of at most 2048 px and 3.75 MB.',
      'website/content/zh/tools/chat.md':
          '且不带其中的信息，例如拍摄地点、时间和所用的相机；'
          '要连同这些信息发送照片，请添加最长边不超过 2048 像素且不超过 3.75 MB 的 JPEG、PNG 或 WebP。',
      'website/content/en/tools/agents.md':
          'or made a JPEG of at most 2048 px without their details, such as '
          'where and when they were taken.',
      'website/content/zh/tools/agents.md':
          '或转为最长边不超过 2048 像素、不带拍摄地点和时间等信息的 JPEG。',
      'website/content/en/tools/ocr.md':
          'a picture Buddy fits goes without its details, such as where and '
          'when it was taken.',
      'website/content/zh/tools/ocr.md': '经 Buddy 缩放的图片不带拍摄地点和时间等信息。',
      // Its colour profile kept (COLOUR-PROFILE B; DOC-AA11).
      'docs/AGENT_DESIGN.md':
          'or a JPEG of at most 2048 px that carries nothing of the original '
          'but its colour profile (owner, 2026-11-27; COLOUR-PROFILE B)',
    };
    for (final MapEntry(key: path, value: text) in said.entries) {
      test(path, () => expect(_prose(path), contains(text)));
    }

    test('no page still says a remade picture keeps its details', () {
      const stale = [
        'keeping its details',
        'keeps their details',
        "keeps the photo's details",
        'which keeps them',
        'keeping them.',
        'a fitted photo keeps',
        'a photo Buddy fits keeps',
        "keeps the original's details",
        "keeping the original's details",
        'that a remade one keeps its details',
        "gives it the original's details",
        'and its colour profile and EXIF stay',
        '并保留其中的信息',
        '并保留照片中的这些信息',
        '并保留这些信息',
        '并保留其中信息',
        '缩放后的照片会保留',
        '经 Buddy 缩放的照片会保留',
      ];
      for (final path in [...said.keys, 'website/content/en/tools/draw.md']) {
        for (final phrase in stale) {
          expect(_prose(path), isNot(contains(phrase)), reason: path);
        }
      }
    });
  });

  // DRAW-PHONE-ORIG A (owner, 2026-11-27): Draw's Photo and Camera on a
  // phone take the photo's own file, as Chat does.
  group('DRAW-PHONE-ORIG A: Draw on a phone sends the photo as chosen', () {
    const said = {
      'website/content/en/tools/draw.md':
          'On a phone or tablet, **Photo** and **Camera** send the photo as '
          'you chose it, as Chat does: a JPEG, PNG or WebP of at most 2048 px '
          'and 3.75 MB goes as it is, with its details; any other photo (a '
          'larger one, a HEIC as iPhones save them, or a GIF) becomes a JPEG '
          'of at most 2048 px, without its details, such as where and when '
          'it was taken.',
      'website/content/zh/tools/draw.md':
          '在手机或平板上，**照片**和**拍照**与聊天一样按你选择时的原样发送照片：'
          '最长边不超过 2048 像素且不超过 3.75 MB 的 JPEG、PNG 或 WebP 会原样发送，带有其中的信息；'
          '其他照片（更大的照片、iPhone 保存的 HEIC 或 GIF）会转为最长边不超过 2048 像素的 JPEG，'
          '不带拍摄地点和时间等信息。',
      'DESIGN.md':
          "Draw's **Photo** and **Camera** on a phone take the same path "
          '(owner, 2026-11-27, DRAW-PHONE-ORIG A)',
    };
    for (final MapEntry(key: path, value: text) in said.entries) {
      test(path, () => expect(_prose(path), contains(text)));
    }

    test('no page still says Draw on a phone sends the picker\'s copy', () {
      const stale = [
        'a **Photo** pick is limited to 4096 px wide',
        'each pick is saved again before Buddy reads it',
        '**照片**中选取的图片宽度最多 4096 px',
        '每张选取的图片会先重新保存一次',
      ];
      for (final path in said.keys) {
        for (final phrase in stale) {
          expect(_prose(path), isNot(contains(phrase)), reason: path);
        }
      }
    });
  });

  // PHOTO-DETAILS-UNREAD B (owner, 2026-11-27, reversing PHOTO-ASIS-SIZE
  // B): a JPEG, PNG or WebP goes as it is only up to 2048 px and 3.75 MB
  // again, in Chat, the Workshop and Draw on a phone, as a model is given a
  // photo's pixels, not its details; a larger one is made at most 2048 px.
  group('PHOTO-DETAILS-UNREAD B: photos go as they are only up to 2048 px', () {
    const said = {
      'DESIGN.md':
          'a JPEG, PNG or WebP at most 2048 px on its longer side '
          '(`chatImageMaxSide`) and 3.75 MB',
      'docs/AGENT_DESIGN.md':
          'as chosen when a JPEG, PNG or WebP of at most 2048 px and 3.75 MB '
          '(owner, 2026-11-27, PHOTO-DETAILS-UNREAD B, reversing '
          "PHOTO-ASIS-SIZE B's 8000 px)",
      'PRIVACY.md':
          'Chat and the agent Workshop send a JPEG, PNG or WebP photo of at '
          'most 2048 pixels and 3.75 MB as it is; any other photo is made a '
          'JPEG of at most 2048 pixels',
      'website/content/en/privacy.md':
          'Chat and the Workshop send a JPEG, PNG or WebP photo of at most '
          '2048 px and 3.75 MB as it is; any other photo becomes a JPEG of at '
          'most 2048 px',
      'website/content/zh/privacy.md':
          '聊天和工坊会原样发送最长边不超过 2048 像素且不超过 3.75 MB 的 JPEG、PNG 或 WebP 照片；'
          '其他照片会在你添加时转为最长边不超过 2048 像素的 JPEG',
      'website/content/en/tools/chat.md':
          'A JPEG, PNG or WebP picture of at most 2048 px and 3.75 MB goes to '
          'the model as you chose it. Any other picture (a larger one, as most '
          'camera photos are, or a GIF) is resized to at most 2048 px',
      'website/content/zh/tools/chat.md':
          '最长边不超过 2048 像素且不超过 3.75 MB 的 JPEG、PNG 或 WebP 图片会按你选择时的原样发送给模型。'
          '其他图片（更大的图片，例如大多数相机照片，或 GIF）会缩放至最长边 2048 像素',
      'website/content/en/tools/agents.md':
          'Photos go as in Chat: as you chose them (a JPEG, PNG or WebP of at '
          'most 2048 px and 3.75 MB), or made a JPEG of at most 2048 px',
      'website/content/zh/tools/agents.md':
          '照片的处理与聊天相同：按你选择时的原样发送（最长边不超过 2048 像素且不超过 3.75 MB 的 '
          'JPEG、PNG 或 WebP），或转为最长边不超过 2048 像素',
      'website/content/en/tools/draw.md':
          'a JPEG, PNG or WebP of at most 2048 px and 3.75 MB goes as it is',
      'website/content/zh/tools/draw.md':
          '最长边不超过 2048 像素且不超过 3.75 MB 的 JPEG、PNG 或 WebP 会原样发送',
    };
    for (final MapEntry(key: path, value: text) in said.entries) {
      test(path, () => expect(_prose(path), contains(text)));
    }

    test('DESIGN.md names the answer, its reason in Anthropic\'s words, and '
        'a camera\'s photo made again', () {
      final design = _prose('DESIGN.md');
      for (final text in [
        '(owner, 2026-11-27, PHOTO-DETAILS-UNREAD B, reversing '
            'PHOTO-ASIS-SIZE B, which sent photos as they are up to 8000 px)',
        "as a model is given a photo's pixels and not its details: "
            "Anthropic's vision page (read 2026-11-27) says \"Does Claude read "
            'image metadata? No, Claude does not parse or receive any metadata '
            'from images passed to it."',
        "Any other picture (larger, as a camera's photo of about 4000 × 3000 "
            'px is, or a GIF',
        'a shot over 2048 px, as cameras take them, is then made again like '
            'any other picture, without them',
      ]) {
        expect(design, contains(text));
      }
    });

    test('no page still says 8000 px is the limit for going as it is', () {
      const stale = [
        'of at most 8000 px and 3.75 MB',
        'of at most 8000 pixels and 3.75 MB',
        'at most 8000 px on its longer side',
        'PHOTO-ASIS-SIZE B: as it is up to 8000 px',
        'goes as taken',
        'a shot within 8000 px',
        'as many camera photos are, goes',
        'which a remade picture keeps while one sent as it is',
        '最长边不超过 8000 像素且不超过 3.75 MB',
        '最长边不超过 8000 px 且不超过 3.75 MB',
        '（很多相机照片都是这样）',
      ];
      for (final path in said.keys) {
        for (final phrase in stale) {
          expect(_prose(path), isNot(contains(phrase)), reason: path);
        }
      }
    });
  });

  // COLOUR-PROFILE B (owner, 2026-11-27): a remade picture keeps the
  // original's colour profile and nothing else.
  test('COLOUR-PROFILE B: DESIGN.md says a remade picture keeps its colour '
      'profile only', () {
    final design = _prose('DESIGN.md');
    for (final text in [
      'Its colour profile (ICC) stays and nothing else (owner, 2026-11-27, '
          'COLOUR-PROFILE B), so a picture in a wider colour space (Display '
          'P3, Adobe RGB) looks as the photo does',
      'the image package decodes without converting colours, so the remade '
          "pixels are still the profile's",
      'with nothing of the photo it marks up, not even its colour profile: '
          "Flutter turns the photo's colours into sRGB as it decodes it "
          '(Impeller, its default renderer) or as it draws it (Skia)',
      "the phone's JPEG stays as the phone made it (COLOUR-PROFILE B)",
      'nothing of the original goes with it but its colour profile',
    ]) {
      expect(design, contains(text));
    }
    for (final stale in [
      "leaving out the profile too is a builder's default",
      'is then read as sRGB',
      'or colour profile (owner, 2026-11-27',
    ]) {
      expect(design, isNot(contains(stale)));
    }
  });

  test('COLOUR-PROFILE B: the privacy pages and the Chat guide say a remade '
      'photo keeps its colours', () {
    const said = {
      'PRIVACY.md':
          'A photo Buddy makes again keeps only its color profile, which '
          'says how its colors are shown, so they look as they did.',
      'website/content/en/privacy.md':
          'A photo Buddy makes again keeps only its color profile, which '
          'says how its colors are shown, so they look as they did.',
      'website/content/zh/privacy.md':
          'Buddy 重新生成的照片只保留说明颜色如何显示的色彩配置文件，因此颜色和原来一样。',
      'website/content/en/tools/chat.md':
          'A converted photo keeps only its color profile, so its colors '
          'look as they did.',
      'website/content/zh/tools/chat.md': '转换后的照片只保留色彩配置文件，因此颜色和原来一样。',
    };
    for (final MapEntry(key: path, value: text) in said.entries) {
      expect(_prose(path), contains(text), reason: path);
    }
  });

  // OCR-VISION-PHONE A (owner, 2026-11-27): OCR on a phone keeps the
  // picker's copy of at most 4096 px; its Vision sends that copy.
  test('OCR-VISION-PHONE A: OCR keeps the picker\'s copy, which Vision '
      'sends', () {
    expect(
      _prose('DESIGN.md'),
      contains(
        'OCR keeps that copy rather than taking the original as Chat does, '
        'and its Vision sends it to the vision model, which reads text in it '
        'as well as in the original (owner, 2026-11-27, OCR-VISION-PHONE A)',
      ),
    );
    for (final (path, text) in [
      // The picker's copy, not the photo's own file (DOC-AA29).
      (
        'website/content/en/tools/ocr.md',
        'On a phone, it is the copy the photo picker or camera makes, not the '
            "photo's own file: the photo picker and camera scale a picture "
            'wider than 4096 px to 4096 px wide',
      ),
      (
        'website/content/zh/tools/ocr.md',
        '在手机上，收到的是相册或相机生成的副本，而不是照片本身的文件：'
            '相册和相机会把宽度超过 4096 像素的图片缩小到 4096 像素宽',
      ),
      (
        'website/content/en/tools/ocr.md',
        "Sends the image to that model's provider.",
      ),
      ('website/content/zh/tools/ocr.md', '把图片发送给该模型的服务商处理'),
    ]) {
      expect(_prose(path), contains(text), reason: path);
    }
  });

  // ANDROID-LOC B: no new permission; the guides say how to send a photo's
  // location from Android.
  group('ANDROID-LOC B: on Android, File keeps a photo\'s location', () {
    const said = {
      // The location goes only with a photo sent as it is (DOC-AA29).
      'website/content/en/tools/chat.md':
          "On Android, the photo picker (**Photo**) removes a photo's "
          'location before Buddy gets it: to send a photo with its location, '
          'choose it with **File**, which on Android lists pictures too and '
          'adds them as photos. The location goes only with a photo sent as '
          'it is, within those limits, so not with a larger one, as most '
          'camera photos are.',
      'website/content/zh/tools/chat.md':
          '在 Android 上，照片选择器（**照片**）会在 Buddy 拿到照片之前去掉其中的拍摄地点：'
          '要连同地点发送照片，请用**文件**选择它；在 Android 上，**文件**也会列出图片，并把它们作为照片添加。'
          '只有按原样发送、不超过上述限制的照片才会带上地点，因此较大的照片（大多数相机照片都是如此）不会带上。',
      'website/content/en/tools/agents.md':
          'On Android, to send a photo with its location, which Android\'s '
          'photo picker (**Photo**) removes, choose it with **File**: the '
          'location goes only with a photo sent as it is, so not with a '
          'larger one, as most camera photos are.',
      'website/content/zh/tools/agents.md':
          '在 Android 上，照片选择器（**照片**）会去掉照片的拍摄地点；要连同地点发送照片，请用**文件**选择它：'
          '只有按原样发送的照片才会带上地点，因此较大的照片（大多数相机照片都是如此）不会带上。',
      'website/content/en/tools/draw.md':
          'On Android, a reference picked with **Photo** comes without its '
          "location: Android's photo picker removes it before Buddy gets the "
          'picture.',
      'website/content/zh/tools/draw.md':
          '在 Android 上，用**照片**选的参考图不带拍摄地点：Android 的照片选择器会在 Buddy 拿到图片之前去掉它。',
      'website/content/en/privacy.md':
          "On Android, the system's photo picker removes a photo's location "
          'first; a photo you choose with **File** keeps it when it goes as '
          'it is, within those limits.',
      'website/content/zh/privacy.md':
          '在 Android 上，系统的照片选择器会先去掉照片的拍摄地点；用**文件**选择的照片在按原样发送（不超过上述限制）时会保留它。',
      'PRIVACY.md':
          'On Android, the system photo picker removes a photo\'s location '
          'first; a photo chosen with File keeps it when it is sent as it is, '
          'within those limits.',
      'DESIGN.md':
          'Buddy asks for neither (owner, 2026-11-27, ANDROID-LOC B: no new '
          'permission).',
    };
    for (final MapEntry(key: path, value: text) in said.entries) {
      test(path, () => expect(_prose(path), contains(text)));
    }

    test('Buddy asks for no media location permission', () {
      expect(
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
        isNot(contains('ACCESS_MEDIA_LOCATION')),
      );
    });
  });
}
