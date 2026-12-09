import 'package:flutter/material.dart';

import '../../../listening/domain/controller/listening_controller.dart';
import '../../data/services/pronunciation_calibration_service.dart';
import '../../data/services/wake_phrase_storage.dart';
import '../../domain/models/wake_phrase_config.dart';

/// Screen allowing the user to choose or customize SiriBot's active wake word.
///
/// Features:
/// - Predefined offline wake phrases (Three, Hey Siri, Jarvis, Alexa, Computer).
/// - Custom wake phrase option (1-4 English words) with on-device 5-sample pronunciation calibration.
/// - Instant update to the offline wake-word engine and persistent preferences.
/// - Dark theme with lavender accents matching SiriBot visual conventions.
class WakeWordScreen extends StatefulWidget {
  final ListeningController? listeningController;
  final WakePhraseStorage? wakePhraseStorage;
  final PronunciationCalibrationService? calibrationService;

  const WakeWordScreen({
    super.key,
    this.listeningController,
    this.wakePhraseStorage,
    this.calibrationService,
  });

  @override
  State<WakeWordScreen> createState() => _WakeWordScreenState();
}

class _WakeWordScreenState extends State<WakeWordScreen> {
  late final WakePhraseStorage _storage;
  late final PronunciationCalibrationService _calibrationService;
  late WakePhraseConfig _selectedConfig;
  bool _isCustomSelected = false;
  late final TextEditingController _customTextController;
  String? _errorMessage;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _storage = widget.wakePhraseStorage ?? WakePhraseStorage.instance;
    _calibrationService =
        widget.calibrationService ?? PronunciationCalibrationService();
    _calibrationService.addListener(_onCalibrationChanged);
    _selectedConfig = _storage.activeConfig;
    _isCustomSelected = _selectedConfig.isCustom;
    _customTextController = TextEditingController(
      text: _isCustomSelected ? _selectedConfig.phrase : '',
    );
  }

  void _onCalibrationChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _calibrationService.removeListener(_onCalibrationChanged);
    if (widget.calibrationService == null) {
      _calibrationService.dispose();
    }
    _customTextController.dispose();
    super.dispose();
  }

  void _selectPredefined(WakePhraseConfig config) {
    setState(() {
      _isCustomSelected = false;
      _selectedConfig = config;
      _errorMessage = null;
    });
  }

  void _selectCustom() {
    setState(() {
      _isCustomSelected = true;
      _errorMessage = null;
    });
  }

  Future<void> _saveWakeWord() async {
    WakePhraseConfig configToSave;

    if (_isCustomSelected) {
      final phrase = _customTextController.text.trim();
      final validationError = BpeTokenizer.validatePhrase(phrase);
      if (validationError != null) {
        setState(() {
          _errorMessage = validationError;
        });
        return;
      }

      final isAlreadySaved = _selectedConfig.isCustom &&
          _selectedConfig.phrase.toLowerCase() == phrase.toLowerCase();

      if (!_calibrationService.isCalibrationComplete && !isAlreadySaved) {
        setState(() {
          _errorMessage =
              'Please complete all 5 pronunciation samples before saving.';
        });
        return;
      }

      try {
        configToSave = WakePhraseConfig.custom(
          phrase: phrase,
          tokenizedKeyword: _calibrationService.calibratedTokens ??
              (isAlreadySaved ? _selectedConfig.tokenizedKeyword : null),
        );
      } catch (e) {
        setState(() {
          _errorMessage = 'Invalid wake phrase: $e';
        });
        return;
      }
    } else {
      configToSave = _selectedConfig;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      // 1. Save to local preferences
      await _storage.saveConfig(configToSave);

      // 2. Reconfigure active detector if controller provided
      if (widget.listeningController != null) {
        await widget.listeningController!.updateWakePhrase(configToSave);
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Active wake word set to "${configToSave.phrase}"'),
            backgroundColor: const Color(0xFF4CAF50),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Failed to apply wake word: $e';
          _isSaving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final Color cardBg = isDark ? const Color(0xFF171B2A) : Colors.white;
    final Color innerBg = isDark ? const Color(0xFF0A0C12) : const Color(0xFFF1F5F9);
    final Color borderSubtle = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : const Color(0xFFE2E8F0);
    final Color mutedText = colorScheme.onSurface.withValues(alpha: 0.62);

    final activePhrase = _storage.activeConfig.phrase;
    final phrase = _customTextController.text.trim();
    final isAlreadySaved = _selectedConfig.isCustom &&
        _selectedConfig.phrase.toLowerCase() == phrase.toLowerCase();
    final bool canSave = !_isSaving &&
        (!_isCustomSelected ||
            _calibrationService.isCalibrationComplete ||
            isAlreadySaved);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text(
          'Choose Wake Word',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Current active phrase info banner
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: colorScheme.primary.withValues(alpha: 0.28),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: colorScheme.primary.withValues(alpha: 0.14),
                      ),
                      child: Icon(
                        Icons.record_voice_over_rounded,
                        color: colorScheme.primary,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Active Wake Word',
                            style: TextStyle(
                              fontSize: 12,
                              color: mutedText,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '"$activePhrase"',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: colorScheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              Text(
                'Select a phrase to activate CALIO locally. Anyone speaking the phrase will wake the assistant.',
                style: TextStyle(
                  fontSize: 14,
                  color: mutedText,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),

              // Predefined Choices
              ...WakePhraseConfig.predefinedChoices.map((config) {
                final isSelected = !_isCustomSelected &&
                    _selectedConfig.id == config.id;
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? colorScheme.primary.withValues(alpha: 0.12)
                        : cardBg,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isSelected ? colorScheme.primary : borderSubtle,
                      width: isSelected ? 1.5 : 1.0,
                    ),
                  ),
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(14),
                    child: ListTile(
                      title: Text(
                        config.phrase,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: isSelected
                              ? colorScheme.primary
                              : colorScheme.onSurface,
                        ),
                      ),
                      subtitle: Text(
                        config.id == 'three'
                            ? 'Default wake word (well-tested)'
                            : 'Supported offline wake phrase',
                        style: TextStyle(
                          fontSize: 12,
                          color: mutedText,
                        ),
                      ),
                      trailing: isSelected
                          ? Icon(
                              Icons.check_circle_rounded,
                              color: colorScheme.primary,
                            )
                          : Icon(
                              Icons.radio_button_unchecked,
                              color: mutedText,
                            ),
                      onTap: () => _selectPredefined(config),
                    ),
                  ),
                );
              }),

              // Custom Phrase Card
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(
                  color: _isCustomSelected
                      ? colorScheme.primary.withValues(alpha: 0.12)
                      : cardBg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _isCustomSelected ? colorScheme.primary : borderSubtle,
                    width: _isCustomSelected ? 1.5 : 1.0,
                  ),
                ),
                child: Column(
                  children: [
                    Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(14),
                      child: ListTile(
                        title: Text(
                          'Custom Phrase',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: _isCustomSelected
                                ? colorScheme.primary
                                : colorScheme.onSurface,
                          ),
                        ),
                        subtitle: Text(
                          'Type your own wake phrase (1-4 words, English)',
                          style: TextStyle(fontSize: 12, color: mutedText),
                        ),
                        trailing: _isCustomSelected
                            ? Icon(
                                Icons.check_circle_rounded,
                                color: colorScheme.primary,
                              )
                            : Icon(
                                Icons.radio_button_unchecked,
                                color: mutedText,
                              ),
                        onTap: _selectCustom,
                      ),
                    ),
                    if (_isCustomSelected) ...[
                      Padding(
                        padding: const EdgeInsets.only(
                            left: 16, right: 16, bottom: 8),
                        child: TextField(
                          controller: _customTextController,
                          style: TextStyle(color: colorScheme.onSurface),
                          decoration: InputDecoration(
                            hintText: 'e.g. Hey Assistant, Friday',
                            hintStyle: TextStyle(color: mutedText),
                            filled: true,
                            fillColor: innerBg,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: borderSubtle),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide:
                                  BorderSide(color: colorScheme.primary),
                            ),
                          ),
                          onChanged: (text) {
                            if (_calibrationService.calibratedPhrase != null &&
                                _calibrationService.calibratedPhrase !=
                                    text.trim().toUpperCase()) {
                              _calibrationService.reset();
                            }
                            if (_errorMessage != null) {
                              setState(() {
                                _errorMessage = null;
                              });
                            }
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(
                            left: 16, right: 16, bottom: 16),
                        child: _buildPronunciationSection(),
                      ),
                    ],
                  ],
                ),
              ),

              if (_errorMessage != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    _errorMessage!,
                    style: TextStyle(color: colorScheme.error, fontSize: 13),
                  ),
                ),

              const SizedBox(height: 24),

              // Save Button
              ElevatedButton(
                onPressed: canSave ? _saveWakeWord : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: colorScheme.primary,
                  disabledBackgroundColor:
                      colorScheme.primary.withValues(alpha: 0.25),
                  foregroundColor: Colors.white,
                  disabledForegroundColor: mutedText,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: _isSaving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        'Save Wake Word',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600),
                      ),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text('Cancel', style: TextStyle(color: mutedText)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPronunciationSection() {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final Color innerBg = isDark ? const Color(0xFF0A0C12) : const Color(0xFFF1F5F9);
    final Color borderSubtle = isDark
        ? Colors.white.withValues(alpha: 0.08)
        : const Color(0xFFE2E8F0);
    final Color mutedText = colorScheme.onSurface.withValues(alpha: 0.62);

    final phrase = _customTextController.text.trim();
    final bool canRecord = phrase.length >= 3 &&
        !_calibrationService.state.isRecording &&
        !_calibrationService.state.isAnalyzing &&
        !_calibrationService.isCalibrationComplete;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: innerBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Pronunciation',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: colorScheme.onSurface,
                ),
              ),
              Text(
                '${_calibrationService.sampleCount}/5',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: _calibrationService.isCalibrationComplete
                      ? const Color(0xFF4CAF50)
                      : colorScheme.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Speak your wake phrase 5 times clearly.',
            style: TextStyle(
              fontSize: 12,
              color: mutedText,
            ),
          ),
          const SizedBox(height: 12),
          // 5-segment progress bar
          Row(
            children: List.generate(5, (index) {
              final isFilled = index < _calibrationService.sampleCount;
              return Expanded(
                child: Container(
                  margin: EdgeInsets.only(right: index < 4 ? 6.0 : 0.0),
                  height: 6,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(3),
                    color: isFilled ? colorScheme.primary : borderSubtle,
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 14),
          // Record button & Reset control
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: canRecord
                    ? () => _calibrationService.startRecordingSample(phrase)
                    : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: _calibrationService.state.isRecording
                      ? colorScheme.error
                      : colorScheme.primary,
                  disabledBackgroundColor: borderSubtle,
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: _calibrationService.state.isRecording
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Icon(
                        _calibrationService.isCalibrationComplete
                            ? Icons.check_circle_rounded
                            : Icons.mic_rounded,
                        size: 18,
                        color: canRecord ? Colors.white : mutedText,
                      ),
                label: Text(
                  _calibrationService.isCalibrationComplete
                      ? 'Calibrated'
                      : _calibrationService.state.isRecording
                          ? 'Listening...'
                          : _calibrationService.state.isAnalyzing
                              ? 'Analyzing...'
                              : 'Record sample ${_calibrationService.sampleCount + 1}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: canRecord || _calibrationService.state.isRecording
                        ? Colors.white
                        : mutedText,
                  ),
                ),
              ),
              if (_calibrationService.sampleCount > 0 &&
                  !_calibrationService.state.isRecording) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _calibrationService.reset();
                    });
                  },
                  child: Text(
                    'Reset',
                    style: TextStyle(color: mutedText, fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          // Short status message
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                _calibrationService.isCalibrationComplete
                    ? Icons.check_circle_outline_rounded
                    : _calibrationService.state.isRejected
                        ? Icons.info_outline_rounded
                        : Icons.record_voice_over_outlined,
                size: 15,
                color: _calibrationService.isCalibrationComplete
                    ? const Color(0xFF4CAF50)
                    : _calibrationService.state.isRejected
                        ? const Color(0xFFFFB74D)
                        : mutedText,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _calibrationService.statusMessage,
                  style: TextStyle(
                    fontSize: 12,
                    color: _calibrationService.isCalibrationComplete
                        ? const Color(0xFF4CAF50)
                        : _calibrationService.state.isRejected
                            ? const Color(0xFFFFB74D)
                            : mutedText,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
