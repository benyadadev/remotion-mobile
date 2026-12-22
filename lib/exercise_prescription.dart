class ExercisePrescription {
  final String exerciseId;
  final String exerciseName;
  final int targetReps;
  final int targetSets;
  final int holdSeconds;
  final String poseType;
  final String referenceVideoUrl; // 🟢 เพิ่มตัวนี้

  const ExercisePrescription({
    required this.exerciseId,
    required this.exerciseName,
    required this.targetReps,
    required this.targetSets,
    required this.holdSeconds,
    required this.poseType,
    required this.referenceVideoUrl, // 🟢 เพิ่มตัวนี้
  });
  // 🟢 เพิ่ม Factory สำหรับแปลง JSON ที่ดึงมาจาก Backend
 factory ExercisePrescription.fromJson(Map<String, dynamic> json) {
    return ExercisePrescription(
      exerciseId:
          json['ProgramExerciseID']?.toString() ??
          json['ExerciseID']?.toString() ??
          '',
      exerciseName: json['Exercise_Name'] ?? '',
      targetReps: json['Target_Reps'] ?? 10,
      targetSets: json['Target_Sets'] ?? 1,
      holdSeconds: 10,
      poseType: json['Pose_Type'] ?? 'knee_bend',
      referenceVideoUrl: json['Reference_Video_URL'] ?? '', // 🟢 ดึงลิงก์วิดีโอตรงจาก MySQL
    );
  }
}