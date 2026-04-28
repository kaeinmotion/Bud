import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../app/colors.dart';
import '../services/audio_classifier_service.dart';

class ClassifierScreen extends StatefulWidget {
  final AudioClassifierService classifier;
  const ClassifierScreen({super.key, required this.classifier});

  @override
  State<ClassifierScreen> createState() => _ClassifierScreenState();
}

class _ClassifierScreenState extends State<ClassifierScreen>
    with SingleTickerProviderStateMixin {
  bool _recording = false;
  bool _loading = false;
  String? _error;
  List<ClassificationResult> _results = [];
  int _seconds = 0;
  Timer? _timer;
  late AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      _timer?.cancel();
      setState(() {
        _loading = true;
        _recording = false;
      });
      try {
        final results = await widget.classifier.stopAndClassify();
        setState(() {
          _results = results;
          _loading = false;
          _error = null;
        });
      } catch (e) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    } else {
      setState(() {
        _error = null;
        _results = [];
        _seconds = 0;
      });
      try {
        await widget.classifier.startRecording();
        setState(() => _recording = true);
        _timer = Timer.periodic(const Duration(seconds: 1), (_) {
          setState(() => _seconds++);
        });
      } catch (e) {
        setState(() => _error = e.toString());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = BudsColors.of(context);
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        backgroundColor: colors.background,
        title: Text(
          'Anuran Classifier',
          style: GoogleFonts.poppins(
            color: colors.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        iconTheme: IconThemeData(color: colors.textPrimary),
      ),
      body: Column(
        children: [
          if (!widget.classifier.isLoaded)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'No classifier model loaded. Import an .mlpackage file from the Models screen.',
                textAlign: TextAlign.center,
                style: GoogleFonts.poppins(
                  color: colors.textMuted,
                  fontSize: 14,
                ),
              ),
            ),
          const Spacer(),
          if (_results.isNotEmpty)
            _ResultsList(results: _results, colors: colors),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                _error!,
                style: GoogleFonts.poppins(
                  color: BudsColors.error,
                  fontSize: 13,
                ),
              ),
            ),
          const Spacer(),
          if (_recording)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '${_seconds}s — tap to stop',
                style: GoogleFonts.poppins(
                  color: colors.textMuted,
                  fontSize: 13,
                ),
              ),
            ),
          GestureDetector(
            onTap: widget.classifier.isLoaded && !_loading
                ? _toggleRecording
                : null,
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (_, __) {
                final scale = _recording ? 1.0 + _pulse.value * 0.15 : 1.0;
                return Transform.scale(
                  scale: scale,
                  child: Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _recording
                          ? BudsColors.error
                          : (widget.classifier.isLoaded
                              ? BudsColors.primary
                              : colors.textMuted),
                    ),
                    child: _loading
                        ? const Padding(
                            padding: EdgeInsets.all(20),
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 3,
                            ),
                          )
                        : Icon(
                            _recording ? Icons.stop : Icons.mic,
                            color: Colors.white,
                            size: 36,
                          ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 48),
        ],
      ),
    );
  }
}

class _ResultsList extends StatelessWidget {
  final List<ClassificationResult> results;
  final BudsColors colors;
  const _ResultsList({required this.results, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Results',
            style: GoogleFonts.poppins(
              color: colors.textPrimary,
              fontWeight: FontWeight.w600,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 12),
          ...results.map(
            (r) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          r.label,
                          style: GoogleFonts.poppins(
                            color: colors.textPrimary,
                            fontSize: 14,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '${(r.probability * 100).toStringAsFixed(1)}%',
                        style: GoogleFonts.poppins(
                          color: colors.textMuted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: r.probability,
                      backgroundColor: colors.textMuted.withValues(alpha: 0.15),
                      valueColor: const AlwaysStoppedAnimation(BudsColors.primary),
                      minHeight: 6,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
