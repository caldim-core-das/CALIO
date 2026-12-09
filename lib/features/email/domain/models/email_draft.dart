/// Represents a structured, provider-independent email draft.
class EmailDraft {
  final String id;
  final String? messageId;
  final String provider; // 'gmail', 'outlook', 'intent_fallback'
  final String accountEmail;
  final String userId;
  final String? taskId;
  final String recipient;
  final List<String> cc;
  final List<String> bcc;
  final String subject;
  final String body;
  final int revision;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isSent;
  final String verificationStatus; // 'verified', 'unverified', 'failed', 'requires_user_action'

  const EmailDraft({
    required this.id,
    this.messageId,
    required this.provider,
    required this.accountEmail,
    required this.userId,
    this.taskId,
    required this.recipient,
    this.cc = const <String>[],
    this.bcc = const <String>[],
    required this.subject,
    required this.body,
    this.revision = 1,
    required this.createdAt,
    required this.updatedAt,
    this.isSent = false,
    this.verificationStatus = 'unverified',
  });

  EmailDraft copyWith({
    String? id,
    String? messageId,
    String? provider,
    String? accountEmail,
    String? userId,
    String? taskId,
    String? recipient,
    List<String>? cc,
    List<String>? bcc,
    String? subject,
    String? body,
    int? revision,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isSent,
    String? verificationStatus,
  }) {
    return EmailDraft(
      id: id ?? this.id,
      messageId: messageId ?? this.messageId,
      provider: provider ?? this.provider,
      accountEmail: accountEmail ?? this.accountEmail,
      userId: userId ?? this.userId,
      taskId: taskId ?? this.taskId,
      recipient: recipient ?? this.recipient,
      cc: cc ?? this.cc,
      bcc: bcc ?? this.bcc,
      subject: subject ?? this.subject,
      body: body ?? this.body,
      revision: revision ?? this.revision,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isSent: isSent ?? this.isSent,
      verificationStatus: verificationStatus ?? this.verificationStatus,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'message_id': messageId,
        'provider': provider,
        'account_email': accountEmail,
        'user_id': userId,
        'task_id': taskId,
        'recipient': recipient,
        'cc': cc,
        'bcc': bcc,
        'subject': subject,
        'body': body,
        'revision': revision,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
        'is_sent': isSent,
        'verification_status': verificationStatus,
      };

  factory EmailDraft.fromJson(Map<String, dynamic> json) {
    return EmailDraft(
      id: json['id'] as String? ?? '',
      messageId: json['message_id'] as String?,
      provider: json['provider'] as String? ?? 'gmail',
      accountEmail: json['account_email'] as String? ?? '',
      userId: json['user_id'] as String? ?? 'default_user',
      taskId: json['task_id'] as String?,
      recipient: json['recipient'] as String? ?? '',
      cc: (json['cc'] as List<dynamic>?)?.cast<String>() ?? const <String>[],
      bcc: (json['bcc'] as List<dynamic>?)?.cast<String>() ?? const <String>[],
      subject: json['subject'] as String? ?? '',
      body: json['body'] as String? ?? '',
      revision: json['revision'] as int? ?? 1,
      createdAt: DateTime.tryParse(json['created_at'] as String? ?? '') ?? DateTime.now(),
      updatedAt: DateTime.tryParse(json['updated_at'] as String? ?? '') ?? DateTime.now(),
      isSent: json['is_sent'] as bool? ?? false,
      verificationStatus: json['verification_status'] as String? ?? 'unverified',
    );
  }

  @override
  String toString() =>
      'EmailDraft(id: $id, rev: $revision, to: $recipient, subject: "$subject", status: $verificationStatus)';
}

/// Represents a connected email account with credentials.
class EmailAccount {
  final String email;
  final String provider; // 'gmail', 'outlook'
  final String userId;
  final bool isPrimary;
  final DateTime connectedAt;

  const EmailAccount({
    required this.email,
    required this.provider,
    required this.userId,
    this.isPrimary = true,
    required this.connectedAt,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'email': email,
        'provider': provider,
        'user_id': userId,
        'is_primary': isPrimary,
        'connected_at': connectedAt.toIso8601String(),
      };

  factory EmailAccount.fromJson(Map<String, dynamic> json) => EmailAccount(
        email: json['email'] as String? ?? '',
        provider: json['provider'] as String? ?? 'gmail',
        userId: json['user_id'] as String? ?? 'default_user',
        isPrimary: json['is_primary'] as bool? ?? true,
        connectedAt: DateTime.tryParse(json['connected_at'] as String? ?? '') ?? DateTime.now(),
      );
}

/// Structured execution result of an email operation.
class EmailOperationResult {
  final bool isSuccess;
  final String operation; // 'create_draft', 'get_draft', 'update_draft', 'delete_draft', 'send_draft', 'list_drafts'
  final EmailDraft? draft;
  final List<EmailDraft> drafts;
  final String? providerDraftId;
  final String message;
  final bool isVerified;
  final bool requiresUserAction;
  final String? errorCode;
  final Map<String, dynamic>? rawResponse;

  const EmailOperationResult({
    required this.isSuccess,
    required this.operation,
    this.draft,
    this.drafts = const <EmailDraft>[],
    this.providerDraftId,
    required this.message,
    this.isVerified = false,
    this.requiresUserAction = false,
    this.errorCode,
    this.rawResponse,
  });

  factory EmailOperationResult.success({
    required String operation,
    EmailDraft? draft,
    List<EmailDraft> drafts = const <EmailDraft>[],
    String? providerDraftId,
    required String message,
    bool isVerified = true,
    Map<String, dynamic>? rawResponse,
  }) {
    return EmailOperationResult(
      isSuccess: true,
      operation: operation,
      draft: draft,
      drafts: drafts,
      providerDraftId: providerDraftId ?? draft?.id,
      message: message,
      isVerified: isVerified,
      rawResponse: rawResponse,
    );
  }

  factory EmailOperationResult.failure({
    required String operation,
    required String message,
    String? errorCode,
    Map<String, dynamic>? rawResponse,
  }) {
    return EmailOperationResult(
      isSuccess: false,
      operation: operation,
      message: message,
      isVerified: false,
      errorCode: errorCode,
      rawResponse: rawResponse,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'success': isSuccess,
        'operation': operation,
        'draft': draft?.toJson(),
        'drafts': drafts.map((d) => d.toJson()).toList(),
        'provider_draft_id': providerDraftId,
        'message': message,
        'verified': isVerified,
        'requires_user_action': requiresUserAction,
        if (errorCode != null) 'error_code': errorCode,
      };
}
