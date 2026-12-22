import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_mp_pose_landmarker/flutter_mp_pose_landmarker.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';

import '../chat.dart';
import '../exercise_prescription.dart';
import 'api_config.dart';
import 'program.dart';

class ExerciseScreen extends StatefulWidget {
  final List<ExercisePrescription> prescriptions;
  final VoidCallback? onComplete;
  final Function(int)? onExerciseFinished;
  final String patientId;
  final String patientName;
  final int initialIndex;

  const ExerciseScreen({
    Key? key,
    required this.prescriptions,
    this.onComplete,
    this.onExerciseFinished,
    this.patientId = '1',
    this.patientName = 'ผู้ป่วย',
    this.initialIndex = 0,
  }) : super(key: key);

  @override
  State<ExerciseScreen> createState() => _ExerciseScreenState();
}

class _ExerciseScreenState extends State<ExerciseScreen> {
  StreamSubscription<PoseLandMarker>? _poseSubscription;
  List<PoseLandmarkPoint> _landmarks = [];
  bool _personDetected = false;

  int currentExerciseIndex = 0;
  ExercisePrescription get prescription =>
      widget.prescriptions[currentExerciseIndex];

  late FlutterTts _flutterTts;
  String _lastSpokenMessage = '';
  DateTime _lastSpeakTime = DateTime.now();

  int get targetRep => prescription.targetReps;
  int get targetSet => prescription.targetSets;
  int get holdTargetSeconds => 10;

  String currentLeg = 'ซ้าย';
  int currentRep = 0;
  int completedSets = 0;

  Timer? _holdTimer;
  int _holdSeconds = 0;
  bool _isHoldingCorrectPose = false;

  bool _isResting = false;
  bool _exerciseCompleted = false;

  bool _isWatchingInstruction = true;
  bool _exerciseReady = false;

  VideoPlayerController? _videoController;
  bool _videoFinished = false;
  bool _videoLoading = true;
  String? _videoErrorMessage;

  String feedbackMessage = 'กำลังตรวจจับท่าทาง...';
  String warningMessage = '';

  bool _hasHeelRaised = false;

  @override
  void initState() {
    super.initState();
    currentExerciseIndex = widget.initialIndex;
    _startEverything();
  }

  Future<void> _startEverything() async {
    await _initTts();
    _startPoseDetection();
    _initializeVideo();
  }

  Future<void> _initTts() async {
    _flutterTts = FlutterTts();
    await _flutterTts.setLanguage('th-TH');
    await _flutterTts.setSpeechRate(0.5);
    await _flutterTts.setVolume(1.0);
    await _flutterTts.awaitSpeakCompletion(true);
  }

  Future<void> _speak(String text, {bool force = false}) async {
    if (text.isEmpty) return;
    final now = DateTime.now();
    
    // ป้องกันการพูดซ้ำข้อความเดิมทันที ยกเว้นระบุ force
    if (!force && text == _lastSpokenMessage && now.difference(_lastSpeakTime).inSeconds < 4) {
      return;
    }
    
    _lastSpokenMessage = text;
    _lastSpeakTime = now;
    
    try {
      await _flutterTts.stop();
      await Future.delayed(const Duration(milliseconds: 80));
      await _flutterTts.speak(text);
    } catch (e) {
      debugPrint('TTS error: $e');
    }
  }

  Future<void> _submitWorkoutResult() async {
    try {
      final int finalReps = currentRep > 0
          ? currentRep
          : (prescription.targetReps > 0 ? prescription.targetReps : 10);
      final int finalSets = completedSets > 0 ? completedSets : 1;
      final int programExerciseId = int.tryParse(prescription.exerciseId) ?? 1;

      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/patient/session'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          "patientId": widget.patientId,
          "programId": 1,
          "exercises": [
            {
              "programExerciseID": programExerciseId,
              "completedReps": finalReps,
              "completedSets": finalSets,
              "userNote":
                  "ทำท่า ${_getThaiExerciseName(prescription.exerciseName)} สำเร็จ",
              "feedbackScore": "easy",
            },
          ],
        }),
      );
    } catch (e) {
      debugPrint('Error connecting to backend: $e');
    }
  }

  String _getThaiExerciseName(String englishName) {
    String name = englishName.toLowerCase();
    if (name.contains('seated_knee_extensions') ||
        name.contains('seated knee') ||
        name.contains('นั่งเหยียดเข่า')) {
      return 'ท่านั่งเหยียดเข่า';
    } else if (name.contains('heel_raise') ||
        name.contains('heel raise') ||
        name.contains('เขย่ง')) {
      return 'เขย่งปลายเท้า';
    } else if (name.contains('calf') || name.contains('raises')) {
      return 'ท่าบริหารน่อง';
    } else if (name.contains('hamstring') ||
        name.contains('curls') ||
        name.contains('งอเข่า')) {
      return 'งอเข่าไปด้านหลัง';
    } else if (name.contains('side') ||
        name.contains('leg') ||
        name.contains('กางขา')) {
      return 'กางขาออกด้านข้าง';
    } else if (name.contains('knee') ||
        name.contains('standing') ||
        name.contains('ยกเข่า')) {
      return 'ยกเข่าสูง';
    } else if (name.contains('step') ||
        name.contains('touch') ||
        name.contains('ก้าวเท้า') ||
        name.contains('balance_step')) {
      return 'ท่าก้าวชิด';
    }
    return prescription.exerciseName;
  }

  bool _isStepTouchExercise() {
    String name = prescription.exerciseName.toLowerCase();
    String pType = prescription.poseType.toLowerCase();
    return name.contains('step') ||
        name.contains('touch') ||
        name.contains('ก้าว') ||
        pType.contains('balance_step') ||
        pType.contains('step_touch');
  }

  bool _isHeelRaiseExercise() {
    String name = prescription.exerciseName.toLowerCase();
    String pType = prescription.poseType.toLowerCase();
    return name.contains('heel_raise') ||
        name.contains('heel raise') ||
        name.contains('เขย่ง') ||
        pType.contains('calf_raise') ||
        pType.contains('heel_raise');
  }

  bool _isSeatedKneeExtensionsExercise() {
    String name = prescription.exerciseName.toLowerCase();
    String pType = prescription.poseType.toLowerCase();
    return name.contains('seated_knee_extensions') ||
        name.contains('seated knee') ||
        name.contains('นั่งเหยียดเข่า') ||
        pType.contains('seated_knee_extensions');
  }

  Future<void> _initializeVideo() async {
    String exerciseName = prescription.exerciseName.toLowerCase();
    String videoAsset = 'assets/videos/standing_knee_raise.mp4';

    if (_isHeelRaiseExercise()) {
      videoAsset = 'assets/videos/heel_raise.mp4';
    } else if (_isSeatedKneeExtensionsExercise()) {
      videoAsset = 'assets/videos/seated_knee_extensions.mp4';
    } else if (exerciseName.contains('calf') || exerciseName.contains('raises')) {
      videoAsset = 'assets/videos/calf_raises.mp4';
    } else if (exerciseName.contains('hamstring') ||
        exerciseName.contains('curls') ||
        exerciseName.contains('งอเข่า')) {
      videoAsset = 'assets/videos/hamstring_curls.mp4';
    } else if (exerciseName.contains('side') ||
        exerciseName.contains('leg') ||
        exerciseName.contains('กางขา')) {
      videoAsset = 'assets/videos/side_leg_raise.mp4';
    } else if (exerciseName.contains('knee') ||
        exerciseName.contains('standing') ||
        exerciseName.contains('ยกเข่า')) {
      videoAsset = 'assets/videos/standing_knee_raise.mp4';
    } else if (_isStepTouchExercise()) {
      videoAsset = 'assets/videos/step_touch.mp4';
    }

    if (_videoController != null) {
      final oldController = _videoController;
      _videoController = null;
      oldController?.removeListener(_onVideoProgress);
      await oldController?.dispose();
    }

    if (mounted) {
      setState(() {
        _videoLoading = true;
        _videoErrorMessage = null;
        _videoFinished = false;
        _isWatchingInstruction = true;
        _exerciseReady = false;
        _hasHeelRaised = false;
      });
    }

    final controller = VideoPlayerController.asset(videoAsset);
    _videoController = controller;

    try {
      await controller.initialize().timeout(const Duration(seconds: 10));
      if (!mounted) return;

      await controller.setLooping(false);
      controller.addListener(_onVideoProgress);

      setState(() {
        _videoLoading = false;
        _videoErrorMessage = null;
      });

      await controller.seekTo(Duration.zero);
      await controller.play();
    } catch (e) {
      debugPrint('Video initialization failed: $e');
      if (!mounted) return;

      setState(() {
        _videoLoading = false;
        _videoErrorMessage = 'เปิดวิดีโอสอนไม่ได้: $videoAsset';
      });
    }
  }

  void _onVideoProgress() {
    if (_videoController == null ||
        !_videoController!.value.isInitialized ||
        _videoFinished) {
      return;
    }

    if (!mounted) return;

    final position = _videoController!.value.position;
    final duration = _videoController!.value.duration;

    if (duration > Duration.zero &&
        position >= duration - const Duration(milliseconds: 200)) {
      _videoFinished = true;
      _finishInstructionVideo();
    }
  }

  Future<void> _finishInstructionVideo() async {
    if (!mounted || _videoController == null) return;

    try {
      if (_videoController!.value.isInitialized) {
        await _videoController?.pause();
      }
    } catch (e) {
      debugPrint('Error pausing video: $e');
    }

    final oldController = _videoController;
    _videoController = null;
    oldController?.removeListener(_onVideoProgress);
    await oldController?.dispose();

    if (!mounted) return;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);
    bool isHeelRaise = _isHeelRaiseExercise();
    bool isSeatedExt = _isSeatedKneeExtensionsExercise();

    String instructionText = isHeelRaise
        ? 'หันข้างให้กล้อง แล้วเขย่งปลายเท้าขึ้นลง'
        : (isSeatedExt
              ? 'นั่งบนเก้าอี้ หันข้าง 45 องศา แล้วเหยียดขาค้างไว้ 10 วินาที'
              : 'เริ่มทำท่าตามวิดีโอ');

    setState(() {
      _isWatchingInstruction = false;
      _exerciseReady = true;
      feedbackMessage = 'เริ่มทำท่า $thaiName ได้เลยค่ะ';
      warningMessage = isHeelRaise
          ? 'หันข้างให้กล้อง | เขย่งขึ้นแล้ววางลง'
          : (isSeatedExt ? 'นั่งหันข้าง 45 องศา | เริ่มจากขาซ้าย' : 'เริ่มทำท่า');
    });

    await _speak(
      'ดูวิดีโอตัวอย่างจบแล้วค่ะ เริ่มทำท่า $thaiName $instructionText',
      force: true,
    );
  }

  Future<void> _startExerciseWithoutVideo() async {
    if (!mounted) return;

    await _videoController?.pause();
    await _videoController?.dispose();
    _videoController = null;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    setState(() {
      _isWatchingInstruction = false;
      _exerciseReady = true;
      _videoFinished = true;
      feedbackMessage = 'เริ่มทำท่า $thaiName ได้เลยค่ะ';
      warningMessage = 'เริ่มทำท่าตามวิดีโอ';
    });

    await _speak('เริ่มทำท่า $thaiName ได้เลยค่ะ', force: true);
  }

  Future<void> _startPoseDetection() async {
    try {
      final granted = await PoseLandmarker.checkCameraPermission();
      if (!granted) {
        await PoseLandmarker.requestCameraPermission();
      }

      PoseLandmarker.setConfig(
        delegate: 0,
        model: 1,
        minPoseDetectionConfidence: 0.5,
        minPoseTrackingConfidence: 0.5,
        minPosePresenceConfidence: 0.4,
      );

      _poseSubscription = PoseLandmarker.poseLandmarkStream.listen((pose) {
        if (!mounted) return;
        final landmarks = pose.landmarks;

        bool hasValidBody = false;
        if (landmarks.length >= 33) {
          final leftHip = landmarks[23];
          final rightHip = landmarks[24];
          if (leftHip.presence > 0.2 || rightHip.presence > 0.2) {
            hasValidBody = true;
          }
        }

        setState(() {
          _landmarks = landmarks;
          _personDetected = hasValidBody;

          if (!_personDetected) {
            feedbackMessage = 'กรุณายืน/นั่งให้อยู่ในบริเวณกล้อง';
            warningMessage = '';
          }
        });

        if (_exerciseReady &&
            !_isWatchingInstruction &&
            _personDetected &&
            !_exerciseCompleted &&
            !_isResting) {
          _checkExercise();
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        feedbackMessage = 'ไม่สามารถเปิดกล้องได้';
        warningMessage = e.toString();
      });
    }
  }

  double _calculateAngle(
    PoseLandmarkPoint a,
    PoseLandmarkPoint b,
    PoseLandmarkPoint c,
  ) {
    final radians =
        math.atan2(c.y - b.y, c.x - b.x) - math.atan2(a.y - b.y, a.x - b.x);
    double angle = radians.abs() * 180 / math.pi;
    if (angle > 180) {
      angle = 360 - angle;
    }
    return angle;
  }

  bool _isHeelRaiseUp() {
    if (_landmarks.length < 33) return false;
    double leftKneeAngle = _calculateAngle(_landmarks[23], _landmarks[25], _landmarks[27]);
    double rightKneeAngle = _calculateAngle(_landmarks[24], _landmarks[26], _landmarks[28]);
    
    bool isNotBent = leftKneeAngle > 110 || rightKneeAngle > 110;

    final ankleY = (_landmarks[27].y + _landmarks[28].y) / 2;
    final hipY = (_landmarks[23].y + _landmarks[24].y) / 2;
    
    // ตอนเขย่งขึ้น ระยะห่างระหว่างสะโพกกับข้อเท้าในแกน Y จะต้องน้อยลง (หดสั้นลงกว่าสภาวะปกติ)
    return isNotBent && (ankleY - hipY).abs() < 0.35;
  }

  bool _isHeelRaiseDown() {
    if (_landmarks.length < 33) return false;
    final ankleY = (_landmarks[27].y + _landmarks[28].y) / 2;
    final hipY = (_landmarks[23].y + _landmarks[24].y) / 2;
    
    // ตอนวางส้นลงสุด ยืนเต็มเท้า ระยะแกน Y จะเหยียดออกมากที่สุด (มีค่ามาก)
    return (ankleY - hipY).abs() >= 0.40;
  }

  bool _isLeftKneeExtended() {
    if (_landmarks.length < 33) return false;
    double kneeAngle = _calculateAngle(
      _landmarks[23],
      _landmarks[25],
      _landmarks[27],
    );
    return kneeAngle >= 155;
  }

  bool _isRightKneeExtended() {
    if (_landmarks.length < 33) return false;
    double kneeAngle = _calculateAngle(
      _landmarks[24],
      _landmarks[26],
      _landmarks[28],
    );
    return kneeAngle >= 155;
  }

  void _checkExercise() {
    if (!_personDetected ||
        _isResting ||
        _exerciseCompleted ||
        _isHoldingCorrectPose) {
      return;
    }

    String thaiName = _getThaiExerciseName(prescription.exerciseName);
    bool isHeelRaise = _isHeelRaiseExercise();
    bool isSeatedExt = _isSeatedKneeExtensionsExercise();

    // 1️⃣ ตรรกะท่าเขย่งปลายเท้า
    if (isHeelRaise) {
      bool isUp = _isHeelRaiseUp();
      bool isDown = _isHeelRaiseDown();

      if (isUp && !_hasHeelRaised) {
        _hasHeelRaised = true;
        setState(() {
          feedbackMessage = 'ยกส้นเท้าขึ้นแล้ว! วางส้นเท้าลงเพื่อนับ 1 ครั้ง';
          warningMessage = 'เยี่ยม! ตอนนี้วางส้นเท้าลงได้เลย';
        });
        _speak('วางส้นเท้าลงเลยครับ', force: false);
      } else if (_hasHeelRaised && isDown) {
        _hasHeelRaised = false;
        _completeOneRepForHeelRaise();
      } else {
        if (!_hasHeelRaised) {
          setState(() {
            feedbackMessage = 'ยังไม่นับ: กรุณาเขย่งปลายเท้าขึ้น';
            warningMessage = 'เหตุผล: ระบบยังไม่เห็นการยกส้นขึ้น ลองเขย่งให้พ้นพื้นอีกนิดครับ';
          });
          _speak('กรุณาเขย่งปลายเท้าขึ้นครับ', force: false);
        } else {
          setState(() {
            feedbackMessage = 'ยังไม่นับ: รอวางส้นเท้าลง';
            warningMessage = 'เหตุผล: กรุณาวางส้นเท้าลงให้ราบเพื่อบันทึกคะแนน';
          });
        }
      }
      return;
    }

    // 2️⃣ ท่านั่งเหยียดเข่า: ค้างไว้ 10 วินาที
    if (isSeatedExt) {
      bool isCorrectPose = currentLeg == 'ซ้าย'
          ? _isLeftKneeExtended()
          : _isRightKneeExtended();

      if (isCorrectPose) {
        _startHoldTimer();
      } else {
        _stopHoldTimer();
        setState(() {
          feedbackMessage = 'กำลังทำท่า: $thaiName (ขา$currentLeg)\nนั่งหันข้าง 45 องศา แล้วเหยียดขา $currentLeg ตรงไปข้างหน้า';
          warningMessage = 'เหยียดขา $currentLeg ค้างไว้';
        });
      }
      return;
    }

    bool isCorrectPose = currentLeg == 'ซ้าย'
        ? _isLeftKneeExtended()
        : _isRightKneeExtended();

    if (isCorrectPose) {
      _startHoldTimer();
    } else {
      _stopHoldTimer();
      setState(() {
        feedbackMessage = 'กำลังทำท่า: $thaiName';
        warningMessage = 'ทำท่าตามวิดีโอ';
      });
    }
  }

  void _completeOneRepForHeelRaise() {
    if (!mounted || _exerciseCompleted) return;
    currentRep++;
    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      _speak('$currentRep', force: true);
      setState(() {
        feedbackMessage = 'เก่งมาก! ทำได้ $currentRep / $targetRep ครั้งแล้ว';
        warningMessage = 'เขย่งครั้งถัดไปได้เลย';
      });
      return;
    }

    currentRep = 0;
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่';
    });
    _completeSet();
  }

  void _startHoldTimer() {
    if (_isHoldingCorrectPose) return;

    _isHoldingCorrectPose = true;
    _holdSeconds = 0;
    _holdTimer?.cancel();

    _holdTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        _holdTimer = null;
        return;
      }

      bool stillValid = currentLeg == 'ซ้าย'
          ? _isLeftKneeExtended()
          : _isRightKneeExtended();

      if (!stillValid) {
        timer.cancel();
        _holdTimer = null;
        _isHoldingCorrectPose = false;
        _holdSeconds = 0;
        setState(() {
          feedbackMessage = 'ท่าหลุด! กรุณาค้างขา$currentLegให้ตรง';
          warningMessage = 'ท่าหลุดระหว่างค้างเวลา!';
        });
        return;
      }

      _holdSeconds++;
      if (_holdSeconds <= holdTargetSeconds) {
        _speak('$_holdSeconds', force: true);
      }

      String thaiName = _getThaiExerciseName(prescription.exerciseName);
      setState(() {
        feedbackMessage =
            'กำลังทำท่า: $thaiName (ขา$currentLeg)\nค้างท่าไว้ $_holdSeconds / $holdTargetSeconds วินาที';
        warningMessage = 'ยอดเยี่ยม ค้างไว้ครับ';
      });

      if (_holdSeconds >= holdTargetSeconds) {
        timer.cancel();
        _holdTimer = null;

        Future.delayed(const Duration(seconds: 1), () {
          if (!mounted) return;
          _isHoldingCorrectPose = false;
          _completeOneRepForSeatedExtension();
        });
      }
    });
  }

  void _stopHoldTimer() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _isHoldingCorrectPose = false;
    _holdSeconds = 0;
  }

  void _completeOneRepForSeatedExtension() {
    if (!mounted || _exerciseCompleted) return;
    currentRep++;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);

    if (currentRep < targetRep) {
      currentLeg = currentLeg == 'ซ้าย' ? 'ขวา' : 'ซ้าย';
      String legName = currentLeg;

      _isResting = true;
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (!mounted) return;
        setState(() {
          _isResting = false;
          feedbackMessage = 'สลับมาทำขา $legName แล้ว';
          warningMessage = 'เตรียมพร้อมเหยียดขา $legName';
        });
        _speak('สลับมาทำขา $legName ในท่า $thaiName ต่อค่ะ', force: true);
      });
      return;
    }

    currentRep = 0;
    setState(() {
      feedbackMessage = 'เยี่ยมมาก จบเซตท่า $thaiName แล้วค่ะ';
      warningMessage = 'พักผ่อนสักครู่';
    });
    _completeSet();
  }

  void _completeSet() async {
    _stopHoldTimer();
    completedSets++;

    String thaiName = _getThaiExerciseName(prescription.exerciseName);
    await _submitWorkoutResult();

    if (completedSets >= targetSet) {
      if (currentExerciseIndex < widget.prescriptions.length - 1) {
        if (widget.onExerciseFinished != null) {
          widget.onExerciseFinished!(currentExerciseIndex + 1);
        }
        
        await _speak(
          'ยอดเยี่ยมมากค่ะ ทำท่า $thaiName ครบเซตแล้วค่ะ กำลังเปลี่ยนไปท่าถัดไป',
          force: true,
        );

        Future.delayed(const Duration(milliseconds: 500), () {
          if (!mounted) return;
          setState(() {
            currentExerciseIndex++;
            completedSets = 0;
            currentRep = 0;
            currentLeg = 'ซ้าย';
            _initializeVideo();
          });
        });
        return;
      }

      if (widget.onComplete != null) {
        await _speak('ยอดเยี่ยมมากค่ะ ทำท่า $thaiName ครบทั้งหมดแล้วค่ะ', force: true);
        Future.delayed(const Duration(seconds: 2), () {
          if (!mounted) return;
          widget.onComplete!();
        });
        return;
      }

      setState(() {
        _exerciseCompleted = true;
        _isResting = true;
        feedbackMessage = 'ออกกำลังกายครบทุกท่าของวันนี้แล้ว!';
        warningMessage = 'ทำครบทุกท่าแล้ว 🎉';
      });
      await _speak('ยอดเยี่ยมมากค่ะ วันนี้ออกกำลังกายครบทุกท่าแล้วค่ะ', force: true);

      Future.delayed(const Duration(seconds: 3), () {
        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => Chat(
              patientId: widget.patientId,
              patientName: widget.patientName,
            ),
          ),
        );
      });
      return;
    }

    setState(() {
      _isResting = true;
      feedbackMessage = 'พักผ่อนสักครู่ กำลังเริ่มเซตถัดไปของท่า $thaiName...';
      warningMessage = '';
    });

    await _speak('เยี่ยมมาก จบหนึ่งเซตแล้วค่ะ พักผ่อนสักครู่', force: true);

    Future.delayed(const Duration(seconds: 20), () {
      if (!mounted) return;
      setState(() {
        _isResting = false;
        currentRep = 0;
        currentLeg = 'ซ้าย';
        _holdSeconds = 0;
        _isHoldingCorrectPose = false;
        feedbackMessage = 'เริ่มทำเซตต่อไปของท่า $thaiName ค่ะ';
        warningMessage = 'เตรียมพร้อม';
      });
      _speak(
        'พักผ่อนครบแล้ว เริ่มทำเซตต่อไปของท่า $thaiName ค่ะ',
        force: true,
      );
    });
  }

  @override
  void dispose() {
    _poseSubscription?.cancel();
    _holdTimer?.cancel();
    _flutterTts.stop();
    _videoController?.removeListener(_onVideoProgress);
    _videoController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFC7F3FD),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final screenWidth = constraints.maxWidth;
            final screenHeight = constraints.maxHeight;
            const headerHeight = 58.0;
            final finalCameraHeight = screenHeight * 0.52;

            return Column(
              children: [
                Container(
                  width: double.infinity,
                  height: headerHeight,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  color: const Color(0xFFC7F3FD),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(
                          Icons.arrow_back_ios_new,
                          size: 26,
                          color: Colors.black87,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          _getThaiExerciseName(prescription.exerciseName),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF1B4954),
                          ),
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      const SizedBox(width: 40),
                    ],
                  ),
                ),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Column(
                        children: [
                          SizedBox(
                            width: screenWidth,
                            height: finalCameraHeight,
                            child: ClipRect(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  const NativeCameraPreview(),
                                  IgnorePointer(
                                    child: CustomPaint(
                                      painter: MediaPipeSkeletonPainter(
                                        _landmarks,
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    top: 12,
                                    left: 12,
                                    child: _cameraStatusChip(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: Container(
                              width: double.infinity,
                              color: const Color(0xFFC7F3FD),
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                              child: Column(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceEvenly,
                                children: [
                                  Flexible(
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFF4036),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      alignment: Alignment.center,
                                      child: SingleChildScrollView(
                                        child: Text(
                                          warningMessage.isNotEmpty
                                              ? warningMessage
                                              : 'แจ้งเตือน: พร้อมออกกำลังกาย',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 15,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Flexible(
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFFEB3B),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      alignment: Alignment.center,
                                      child: SingleChildScrollView(
                                        child: Text(
                                          'Feedback: $feedbackMessage',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: Colors.black87,
                                            fontSize: 15,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: _bottomCounter(
                                          title: 'จำนวน',
                                          value: '$currentRep/$targetRep',
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: _bottomCounter(
                                          title: 'เซต',
                                          value: '$completedSets/$targetSet',
                                        ),
                                      ),
                                    ],
                                  ),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      _exerciseCompleted
                                          ? 'ทำครบทุกท่าแล้ว'
                                          : _isResting
                                          ? 'กำลังพัก'
                                          : (_isHeelRaiseExercise()
                                                ? 'กำลังฝึกท่าเขย่งปลายเท้า (นับทันที)'
                                                : (_isSeatedKneeExtensionsExercise()
                                                      ? 'กำลังฝึกท่านั่งเหยียดเข่า (ขา$currentLeg ค้าง 10วิ)'
                                                      : 'กำลังฝึกออกกำลังกาย')),
                                      style: const TextStyle(
                                        color: Color(0xFF1B4954),
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      Offstage(
                        offstage: !_isWatchingInstruction,
                        child: Container(
                          color: Colors.black,
                          child: _buildInstructionVideo(screenWidth),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildInstructionVideo(double screenWidth) {
    if (_videoErrorMessage != null) {
      return Container(
        width: screenWidth,
        color: Colors.black,
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.video_library_outlined,
                color: Colors.white,
                size: 64,
              ),
              const SizedBox(height: 20),
              Text(
                _videoErrorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _startExerciseWithoutVideo,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: Text('เริ่มทำท่าเลย', style: TextStyle(fontSize: 16)),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_videoLoading ||
        _videoController == null ||
        !_videoController!.value.isInitialized) {
      return Container(
        width: screenWidth,
        color: Colors.black,
        child: const Center(child: CircularProgressIndicator()),
      );
    }

    return Container(
      width: screenWidth,
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: _videoController!.value.aspectRatio,
          child: VideoPlayer(_videoController!),
        ),
      ),
    );
  }

  Widget _cameraStatusChip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.5),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _personDetected ? Icons.person : Icons.person_outline,
            color: Colors.white,
            size: 18,
          ),
          const SizedBox(width: 6),
          Text(
            _personDetected ? 'ตรวจพบ' : 'กำลังตรวจจับ',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomCounter({required String title, required String value}) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.08),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '$title: ',
              style: const TextStyle(
                color: Colors.black87,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              value,
              style: const TextStyle(
                color: Colors.black87,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class NativeCameraPreview extends StatelessWidget {
  const NativeCameraPreview({super.key});

  @override
  Widget build(BuildContext context) {
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return const SizedBox.expand(
          child: AndroidView(
            viewType: 'camera_preview_view',
            layoutDirection: TextDirection.ltr,
          ),
        );
      case TargetPlatform.iOS:
        return const SizedBox.expand(
          child: UiKitView(
            viewType: 'camera_preview_view',
            layoutDirection: TextDirection.ltr,
          ),
        );
      default:
        return const Center(
          child: Text('Native camera preview รองรับเฉพาะ Android และ iOS'),
        );
    }
  }
}

class MediaPipeSkeletonPainter extends CustomPainter {
  final List<PoseLandmarkPoint> landmarks;
  static final Map<int, Offset> _smoothedPoints = {};

  const MediaPipeSkeletonPainter(this.landmarks);

  static const List<List<int>> connections = [
    [11, 12],
    [11, 13],
    [13, 15],
    [12, 14],
    [14, 16],
    [11, 23],
    [12, 24],
    [23, 24],
    [23, 25],
    [25, 27],
    [27, 31],
    [24, 26],
    [26, 28],
    [28, 32],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (landmarks.isEmpty) return;

    final linePaint = Paint()
      ..color = const Color(0xFF65F0C0)
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final pointPaint = Paint()
      ..color = const Color(0xFFFF4B61)
      ..style = PaintingStyle.fill;

    final Map<int, Offset> currentPoints = {};
    for (int i = 0; i < landmarks.length; i++) {
      final lm = landmarks[i];
      if (lm.presence < 0.15) continue;

      final rawX = (1.0 - lm.x) * size.width;
      final rawY = lm.y * size.height;
      final rawOffset = Offset(rawX, rawY);

      if (_smoothedPoints.containsKey(i)) {
        final prev = _smoothedPoints[i]!;
        final smoothedX = prev.dx + 0.4 * (rawOffset.dx - prev.dx);
        final smoothedY = prev.dy + 0.4 * (rawOffset.dy - prev.dy);
        currentPoints[i] = Offset(smoothedX, smoothedY);
      } else {
        currentPoints[i] = rawOffset;
      }
    }
    _smoothedPoints.clear();
    _smoothedPoints.addAll(currentPoints);

    for (final connection in connections) {
      final startIndex = connection[0];
      final endIndex = connection[1];

      if (!currentPoints.containsKey(startIndex) ||
          !currentPoints.containsKey(endIndex)) {
        continue;
      }

      canvas.drawLine(
        currentPoints[startIndex]!,
        currentPoints[endIndex]!,
        linePaint,
      );
    }

    currentPoints.forEach((i, point) {
      if (i >= 11) {
        canvas.drawCircle(point, 5.0, pointPaint);
      }
    });
  }

  @override
  bool shouldRepaint(covariant MediaPipeSkeletonPainter oldDelegate) {
    return true;
  }
}
