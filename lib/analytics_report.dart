import 'package:flutter/material.dart';
import 'package:hive/hive.dart';
import 'package:fl_chart/fl_chart.dart';

class AnalyticsReportScreen extends StatefulWidget {
  const AnalyticsReportScreen({super.key});

  @override
  State<AnalyticsReportScreen> createState() => _AnalyticsReportScreenState();
}

class _AnalyticsReportScreenState extends State<AnalyticsReportScreen> {
  late Box statsBox;
  List<Map<String, dynamic>> letterStats = [];
  double avgAccuracy = 0;
  double avgSpeed = 0;
  int totalPoints = 0;
  int streakDays = 0;

  @override
  void initState() {
    super.initState();
    statsBox = Hive.box('letterStats');
    loadStats();
  }

  void loadStats() {
    letterStats = [];
    int totalCorrect = 0;
    int totalWrong = 0;
    double totalTime = 0;
    int count = 0;

    for (var key in statsBox.keys) {
      final data = statsBox.get(key);
      int correct = data['correct'] ?? 0;
      int wrong = data['wrong'] ?? 0;
      double avgTime = data['avgTime'] ?? 0;
      totalCorrect += correct;
      totalWrong += wrong;
      totalTime += avgTime;
      count++;

      letterStats.add({
        'letter': key,
        'correct': correct,
        'wrong': wrong,
        'avgTime': avgTime,
      });
    }

    setState(() {
      avgAccuracy = totalCorrect + totalWrong == 0
          ? 0
          : (totalCorrect / (totalCorrect + totalWrong)) * 100;
      avgSpeed = count == 0 ? 0 : totalTime / count;
      totalPoints = totalCorrect * 10;
      streakDays = Hive.box('gamification').get('streak', defaultValue: 0);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("📊 Performance Report"),
        backgroundColor: Colors.indigo,
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: ListView(
          children: [
            buildSummaryCard(),
            const SizedBox(height: 20),
            buildAccuracyChart(),
            const SizedBox(height: 20),
            buildSpeedChart(),
            const SizedBox(height: 20),
            buildWeakLettersList(),
            const SizedBox(height: 20),
            buildAchievements(),
          ],
        ),
      ),
    );
  }

  Widget buildSummaryCard() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      color: Colors.indigo.shade50,
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Text("Your Learning Summary",
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text("Accuracy: ${avgAccuracy.toStringAsFixed(1)}%"),
            Text("Average Speed: ${avgSpeed.toStringAsFixed(2)} sec/question"),
            Text("Points: $totalPoints"),
            Text("🔥 Streak Days: $streakDays"),
          ],
        ),
      ),
    );
  }

  Widget buildAccuracyChart() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Text("Accuracy by Letter",
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            SizedBox(
              height: 200,
              child: BarChart(
                BarChartData(
                  alignment: BarChartAlignment.spaceAround,
                  barGroups: letterStats.map((data) {
                    double accuracy = (data['correct'] + data['wrong']) == 0
                        ? 0
                        : (data['correct'] /
                        (data['correct'] + data['wrong'])) *
                        100;
                    return BarChartGroupData(
                      x: data['letter'].codeUnitAt(0),
                      barRods: [
                        BarChartRodData(
                          toY: accuracy,
                          width: 10,
                          color: Colors.indigo,
                        ),
                      ],
                    );
                  }).toList(),
                  titlesData: FlTitlesData(
                    show: true,
                    bottomTitles: AxisTitles(
                      sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (value, meta) {
                          String letter = String.fromCharCode(value.toInt());
                          return Text(letter,
                              style: const TextStyle(fontSize: 10));
                        },
                      ),
                    ),
                    leftTitles: AxisTitles(
                      sideTitles: SideTitles(showTitles: true),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildSpeedChart() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Text("Average Response Time",
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            SizedBox(
              height: 200,
              child: LineChart(
                LineChartData(
                  lineBarsData: [
                    LineChartBarData(
                      spots: [
                        for (int i = 0; i < letterStats.length; i++)
                          FlSpot(i.toDouble(),
                              letterStats[i]['avgTime']?.toDouble() ?? 0),
                      ],
                      isCurved: true,
                      dotData: const FlDotData(show: false),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget buildWeakLettersList() {
    List<Map<String, dynamic>> weakLetters = letterStats
        .where((e) => e['wrong'] > e['correct'])
        .toList()
      ..sort((a, b) => b['wrong'].compareTo(a['wrong']));

    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text("⚠️ Weak Letters",
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            if (weakLetters.isEmpty)
              const Text("🎉 No weak letters! Keep it up!")
            else
              Column(
                children: weakLetters.take(5).map((data) {
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor: Colors.red.shade100,
                      child: Text(data['letter'],
                          style: const TextStyle(color: Colors.black)),
                    ),
                    title: Text("Wrong: ${data['wrong']}  Correct: ${data['correct']}"),
                  );
                }).toList(),
              ),
          ],
        ),
      ),
    );
  }

  Widget buildAchievements() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      color: Colors.amber.shade50,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Text("🏅 Achievements",
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            if (avgAccuracy > 90)
              const Text("👑 Accuracy King — Above 90% accuracy!")
            else if (streakDays > 5)
              const Text("🔥 Daily Streak Champion — 5+ days in a row!")
            else if (totalPoints > 500)
                const Text("💪 Learning Warrior — 500+ points earned!")
              else
                const Text("✨ Keep practicing to unlock badges!"),
          ],
        ),
      ),
    );
  }
}
