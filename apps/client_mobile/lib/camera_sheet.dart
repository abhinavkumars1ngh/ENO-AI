import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math;
import 'cloud.dart';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

final _abstractLook = RegExp(
  r"\blook at (?:my|our|this|the) (?:schedule|calendar|agenda|reminders?|steps?|workouts?|health|code|account|messages?|question|conversation)\b",
  caseSensitive: false,
);

final _visualRequest = RegExp(
  r"\b(?:look at (?:this|me|my|the (?:photo|picture|meal|food|dish|plate|sign|label|screen|chart|graph|error(?: message)?|receipt|menu|page|document))|take a look(?:\s*[?.!]*$| at (?:this|my|me))|(?:open|use) (?:your |the |my )?camera|(?:take|snap) (?:a |the )?(?:photo|picture)|(?:can|could) you see(?:\s*[?.!]*$| (?:this|me|my|what|it)\b)|see my (?:meal|food|plate|dish|outfit|hand)|check my (?:meal|food|plate|dish|outfit)|is this (?:meal|food|dish|plate) healthy|what (?:am i|i am|i'm) (?:holding|wearing|showing|looking at)|what do you see|(?:read|identify|describe) (?:this|my) (?:label|sign|text|photo|picture|object|receipt|menu|screen|error(?: message)?|chart|page|note)|(?:can you |could you |please )?read this\s*[?.!]*$|(?:explain|summarize|analyze|analyse) this (?:chart|graph|diagram|slide|table|label|sign|screen|error(?: message)?|receipt)|does this look (?:ok|okay|right)|how (?:is|does) my (?:meal|outfit|food)\b|how's my meal|what(?:'s| is) this(?:\s*[?.!]*$| (?:thing|object|in my hand)\b))",
  caseSensitive: false,
);

bool needsCamera(String question) {
  final norm = question.trim().replaceAll('’', "'");
  if (_abstractLook.hasMatch(norm)) return false;
  return _visualRequest.hasMatch(norm);
}

/// Runs Apple Vision (`VNRecognizeTextRequest`) on-device on iOS (~80 ms on Neural Engine).
/// Returns `null` when unavailable or when no readable text is present.
Future<String?> recognizeTextOnDevice(Uint8List imageBytes) async {
  if (defaultTargetPlatform != TargetPlatform.iOS || imageBytes.isEmpty) {
    return null;
  }
  try {
    final res = await const MethodChannel(
      'local.eno/siri_camera',
    ).invokeMapMethod<String, dynamic>('recognizeText', imageBytes);
    final text = (res?['text'] as String?)?.trim();
    return (text != null && text.isNotEmpty) ? text : null;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

class CameraDecision {
  const CameraDecision.textOnly() : photo = null;
  const CameraDecision.send(this.photo);
  final Uint8List? photo;
}

/// Re-encode decoded pixels so location and other capture metadata stay off the wire.
Future<Uint8List> preparePhoto(Uint8List original) async {
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    try {
      final jpeg = await const MethodChannel(
        'local.eno/siri_camera',
      ).invokeMethod<Uint8List>('compressPhoto', original);
      if (jpeg != null &&
          jpeg.isNotEmpty &&
          jpeg.lengthInBytes <= 2 * 1024 * 1024) {
        return jpeg;
      }
    } on MissingPluginException {
      // Unit and widget tests fall back to the pure-Dart encoder below.
    }
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(original);
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (w, h) => w >= h
        ? ui.TargetImageSize(width: math.min(768, w))
        : ui.TargetImageSize(height: math.min(768, h)),
  );
  try {
    final frame = await codec.getNextFrame();
    try {
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes > 5 * 1024 * 1024) {
        throw const FormatException('Photo unavailable');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

abstract interface class PhotoSession {
  Future<void> start();
  Widget preview();
  Future<Uint8List> capture();
  Future<void> close();
}

class DevicePhotoSession implements PhotoSession {
  CameraController? _controller;
  bool _closed = false;

  @override
  Future<void> start() async {
    final cameras = await availableCameras();
    if (_closed) return;
    if (cameras.isEmpty) throw CameraException('Missing', '');
    final rear = cameras.firstWhere(
      (camera) => camera.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );
    final controller = CameraController(
      rear,
      ResolutionPreset.medium,
      enableAudio: false,
    );
    _controller = controller;
    await controller.initialize();
  }

  @override
  Widget preview() => CameraPreview(_controller!);

  @override
  Future<Uint8List> capture() async {
    final shot = await _controller!.takePicture();
    try {
      if (await shot.length() > 8 * 1024 * 1024) {
        throw const FormatException('Photo too large');
      }
      return await preparePhoto(await shot.readAsBytes());
    } finally {
      final temporary = File(shot.path);
      if (await temporary.exists()) await temporary.delete();
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    final controller = _controller;
    _controller = null;
    await controller?.dispose();
  }
}

class CameraSheet extends StatefulWidget {
  const CameraSheet({
    super.key,
    required this.question,
    this.createSession = DevicePhotoSession.new,
    this.canSend = true,
    this.provider = CloudProvider.modeluxai,
    this.model = visionModel,
    this.livePreview = false,
    this.isLocal = false,
    this.readOnPhone = false,
    this.localDestinationLabel,
    this.onPreviewOpened,
  });
  final String question;
  final CloudProvider provider;
  final String model;
  final bool canSend;
  final bool livePreview;
  final bool isLocal;
  final bool readOnPhone;
  final String? localDestinationLabel;
  final VoidCallback? onPreviewOpened;
  final PhotoSession Function() createSession;
  @override
  State<CameraSheet> createState() => _CameraSheetState();
}

class _CameraSheetState extends State<CameraSheet> with WidgetsBindingObserver {
  PhotoSession? session;
  MemoryImage? photo;

  void _discardPhoto() {
    final previous = photo;
    photo = null;
    if (previous != null) unawaited(previous.evict());
  }

  bool busy = false;
  String message = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    waitingForLivePreview = widget.livePreview;
    if (waitingForLivePreview) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _startLivePreview());
    }
  }

  bool waitingForLivePreview = false;

  void _startLivePreview() {
    if (!mounted ||
        !waitingForLivePreview ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    waitingForLivePreview = false;
    unawaited(_start());
  }

  Future<void> _release() async {
    final current = session;
    session = null;
    await current?.close();
  }

  Future<void> _start() async {
    if (busy || session != null) return;
    final current = widget.createSession();
    setState(() {
      _discardPhoto();
      session = current;
      busy = true;
      message = '';
    });
    try {
      await current.start();
      widget.onPreviewOpened?.call();
      if (mounted && session == current) setState(() => busy = false);
    } catch (e) {
      if (!mounted || session != current) return;
      await _release();
      if (mounted) {
        setState(() {
          busy = false;
          message = e is CameraException && e.code.startsWith('CameraAccess')
              ? 'Allow camera access in phone settings, then try again.'
              : 'Camera unavailable. Try again or cancel.';
        });
      }
    }
  }

  Future<void> _snap() async {
    final current = session;
    final epoch = lifecycleEpoch;
    if (current == null || busy) return;
    setState(() => busy = true);
    try {
      final bytes = await current.capture();
      if (!mounted || session != current) return;
      await _release();
      if (mounted && epoch == lifecycleEpoch) {
        setState(() {
          photo = MemoryImage(bytes);
          busy = false;
        });
      }
    } catch (_) {
      if (!mounted || session != current) return;
      await _release();
      if (mounted) {
        setState(() {
          busy = false;
          message = 'Could not capture the photo. Try again.';
        });
      }
    }
  }

  int lifecycleEpoch = 0;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startLivePreview();
      return;
    }
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    waitingForLivePreview = false;
    lifecycleEpoch++;
    unawaited(_release());
    setState(() {
      _discardPhoto();
      busy = false;
      message = 'Camera paused.';
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_release());
    _discardPhoto();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final review = photo;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    review != null ? 'Review photo' : 'Camera preview',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
              ],
            ),
            if (widget.question.isNotEmpty)
              Text(
                widget.question,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            Expanded(
              child: Center(
                child: busy
                    ? const CircularProgressIndicator()
                    : review != null
                    ? Image(
                        image: review,
                        fit: BoxFit.contain,
                        excludeFromSemantics: false,
                        semanticLabel: 'Your captured photo',
                      )
                    : session != null
                    ? session!.preview()
                    : Text(
                        message.isEmpty
                            ? 'Open the camera to frame a photo.'
                            : message,
                        textAlign: TextAlign.center,
                      ),
              ),
            ),
            Text(
              widget.readOnPhone ? 'Read the text in this photo on your iPhone.' : review == null
                  ? 'The photo stays on this phone until you choose to send it.'
                  : widget.canSend
                  ? (widget.isLocal
                        ? 'Send this photo privately to ${widget.localDestinationLabel ?? 'your Mac'} (${widget.model})? EXIF metadata is stripped and nothing is sent to cloud APIs.'
                        : 'Send this photo and question to ${widget.provider.label} (${widget.model})? Account rates may apply.')
                  : (widget.isLocal
                        ? 'Connect to your Mac with a vision-capable local model to ask about a photo.'
                        : 'Set up your cloud key to ask about a photo.'),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            if (review != null && widget.canSend)
              FilledButton.icon(
                icon: const Icon(Icons.send),
                label: Text(
                  widget.readOnPhone ? 'Read on iPhone' : widget.isLocal
                      ? 'Send photo privately to Mac'
                      : 'Send photo to ${widget.provider.label}',
                ),
                onPressed: () =>
                    Navigator.pop(context, CameraDecision.send(review.bytes)),
              ),
            if (review != null)
              OutlinedButton.icon(
                onPressed: _start,
                icon: const Icon(Icons.replay),
                label: const Text('Retake'),
              )
            else if (session != null)
              IconButton.filled(
                tooltip: 'Take photo',
                iconSize: 36,
                onPressed: busy ? null : _snap,
                icon: const Icon(Icons.camera),
              )
            else
              FilledButton(
                onPressed: busy ? null : _start,
                child: const Text('Open camera'),
              ),
            if (widget.question.isNotEmpty &&
                session == null &&
                review == null &&
                !busy)
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, const CameraDecision.textOnly()),
                child: const Text('Send text only'),
              ),
          ],
        ),
      ),
    );
  }
}
