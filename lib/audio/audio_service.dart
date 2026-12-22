import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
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

  static const _channel = MethodChannel('notes/audio');

  DeviceAudioService() {
    // Keep the file ready after it plays to the end, so a tap can replay it.
    _player.setReleaseMode(ReleaseMode.stop);
    // A few updates a second are plenty; the default is one per screen frame.
    _player.positionUpdater =
        TimerPositionUpdater(interval: const Duration(milliseconds: 200), getPosition: _player.getCurrentPosition);
  }

  /// Android silences the microphone of an app that isn't on screen unless it
  /// shows that it is recording: this keeps a lecture going while you look
  /// something up in another app or the screen turns off.
  Future<void> _keepMic(bool on) async {
    try {
      await _channel.invokeMethod<void>(on ? 'holdMic' : 'releaseMic');
    } catch (_) {
      // Recording still works while the app is open.
    }
  }

  @override
  Future<bool> hasPermission() => _rec.hasPermission();

  @override
  Future<void> startRecording(String path) async {
    // A notebook has no assets folder until something is put in it, and the
    // recorder doesn't make one: the recording would be lost without a word.
    await File(path).parent.create(recursive: true);
    await _rec.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 64000,
          numChannels: 1,
          // A pause would shift everything after it away from the notes.
          audioInterruption: AudioInterruptionMode.none,
          audioRouteChange: AudioRouteChangeMode.follow,
        ),
        path: path);
    await _keepMic(true);
  }

  @override
  Future<void> stopRecording() async {
    try {
      await _rec.stop();
    } finally {
      await _keepMic(false);
    }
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
