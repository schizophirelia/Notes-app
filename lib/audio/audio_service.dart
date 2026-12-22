import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:record/record.dart';

/// Where the player gets a recording from: its file, or on the website what
/// Drive sent.
Future<Source> Function(String path) audioSource = (path) async => DeviceFileSource(path);

/// Records lectures and plays them back. Kept behind an interface so tests
/// (and devices without a microphone) can swap it out.
abstract class AudioService {
  Future<bool> hasPermission();
  Future<void> startRecording(String path);
  Future<void> stopRecording();
  Future<void> play(String path, {int fromMs = 0});
  Future<void> pause();
  Future<void> resume();
  Future<void> seek(int ms);
  Stream<int> get positionMs;
  Stream<bool> get playing;
  Future<void> dispose();
}

class DeviceAudioService implements AudioService {
  final _rec = AudioRecorder();
  final _player = AudioPlayer();
  String? _loaded;

  @override
  Future<bool> hasPermission() => _rec.hasPermission();

  @override
  Future<void> startRecording(String path) =>
      _rec.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, numChannels: 1), path: path);

  @override
  Future<void> stopRecording() async {
    await _rec.stop();
  }

  @override
  Future<void> play(String path, {int fromMs = 0}) async {
    if (_loaded != path) {
      await _player.setSource(await audioSource(path));
      _loaded = path;
    }
    await _player.seek(Duration(milliseconds: fromMs));
    await _player.resume();
  }

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> resume() => _player.resume();

  @override
  Future<void> seek(int ms) => _player.seek(Duration(milliseconds: ms));

  @override
  Stream<int> get positionMs => _player.onPositionChanged.map((d) => d.inMilliseconds);

  @override
  Stream<bool> get playing => _player.onPlayerStateChanged.map((s) => s == PlayerState.playing);

  @override
  Future<void> dispose() async {
    await _rec.dispose();
    await _player.dispose();
  }
}
