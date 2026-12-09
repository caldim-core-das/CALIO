/// Base failure class for SiriBot Online listening domain.
abstract class Failure {
  final String message;
  final dynamic cause;

  const Failure(this.message, [this.cause]);

  @override
  String toString() =>
      '$runtimeType: $message${cause != null ? ' (Cause: $cause)' : ''}';
}

/// Microphone permission failure (denied or permanently denied).
class PermissionFailure extends Failure {
  final bool isPermanentlyDenied;

  const PermissionFailure(
    super.message, [
    super.cause,
    this.isPermanentlyDenied = false,
  ]);
}

/// Audio capture failure (hardware busy, initialization failure, buffer overflow).
class AudioCaptureFailure extends Failure {
  const AudioCaptureFailure(super.message, [super.cause]);
}

/// ASR provider failure.
class AsrProviderFailure extends Failure {
  final String providerName;

  const AsrProviderFailure(
    super.message, [
    super.cause,
    this.providerName = '',
  ]);
}

/// ASR quota or free tier credits exhausted failure.
class AsrQuotaExhaustedFailure extends AsrProviderFailure {
  const AsrQuotaExhaustedFailure(
    super.message, [
    super.cause,
    super.providerName = 'AssemblyAI',
  ]);
}

/// ASR concurrency limit failure (e.g. "Too many concurrent sessions").
class AsrConcurrencyFailure extends AsrStreamFailure {
  final Duration backoffDuration;

  const AsrConcurrencyFailure(
    super.message, [
    super.cause,
    this.backoffDuration = const Duration(seconds: 60),
    super.providerName = 'AssemblyAI',
  ]);
}

/// ASR network connectivity or timeout failure.
class AsrNetworkFailure extends AsrProviderFailure {
  const AsrNetworkFailure(
    super.message, [
    super.cause,
    super.providerName = 'AssemblyAI',
  ]);
}

/// ASR configuration or authentication failure.
class AsrConfigurationFailure extends AsrProviderFailure {
  const AsrConfigurationFailure(
    super.message, [
    super.cause,
    super.providerName = 'AssemblyAI',
  ]);
}

/// ASR WebSocket streaming protocol failure.
class AsrStreamFailure extends AsrProviderFailure {
  const AsrStreamFailure(
    super.message, [
    super.cause,
    super.providerName = 'AssemblyAI',
  ]);
}

/// Wake-word engine or model failure.
class WakeWordFailure extends Failure {
  const WakeWordFailure(super.message, [super.cause]);
}

/// Exception thrown when attempting to use a candidate provider before Phase 2 integration.
class UnintegratedProviderException implements Exception {
  final String providerName;
  final String details;

  const UnintegratedProviderException(this.providerName, [this.details = '']);

  String get message => details.isNotEmpty ? details : 'Candidate provider unintegrated in Phase 1';

  @override
  String toString() =>
      'UnintegratedProviderException: $providerName is currently in candidate status (Phase 1). $details';
}
