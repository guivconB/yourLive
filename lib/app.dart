import 'package:material_ui/material_ui.dart';

import 'core/theme/app_theme.dart';
import 'data/engine/android_root_encoder_engine.dart';
import 'data/storage/secure_destination_storage.dart';
import 'domain/interfaces/destination_storage.dart';
import 'domain/interfaces/stream_output_engine.dart';
import 'presentation/controllers/live_controller.dart';
import 'presentation/screens/live_studio_screen.dart';

class YourLiveApp extends StatefulWidget {
  const YourLiveApp({super.key, this.engine, this.storage});

  final StreamOutputEngine? engine;
  final DestinationStorage? storage;

  @override
  State<YourLiveApp> createState() => _YourLiveAppState();
}

class _YourLiveAppState extends State<YourLiveApp> {
  late final LiveController _controller;

  @override
  void initState() {
    super.initState();
    _controller = LiveController(
      engine: widget.engine ?? AndroidRootEncoderEngine(),
      storage: widget.storage ?? SecureDestinationStorage(),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'YourLive',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark(),
      home: LiveStudioScreen(controller: _controller),
    );
  }
}
