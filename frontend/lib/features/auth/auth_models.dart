import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';

enum UserRole {
  patient('patient', 'Patient', '/patient'),
  physiotherapist('physiotherapist', 'Physiotherapist', '/physio'),
  admin('admin', 'Admin', '/admin');

  const UserRole(this.apiValue, this.label, this.homePath);

  final String apiValue;
  final String label;
  final String homePath;

  static UserRole fromApi(String value) =>
      values.firstWhere((role) => role.apiValue == value);

  /// Each role keeps one accent colour everywhere it is named.
  Color get accent => switch (this) {
    UserRole.patient => AppColors.primary,
    UserRole.physiotherapist => AppColors.navy,
    UserRole.admin => AppColors.admin,
  };

  Color get tint => switch (this) {
    UserRole.patient => AppColors.primaryTint,
    UserRole.physiotherapist => AppColors.navyTint,
    UserRole.admin => AppColors.adminTint,
  };

  IconData get icon => switch (this) {
    UserRole.patient => Icons.accessibility_new_rounded,
    UserRole.physiotherapist => Icons.medical_services_outlined,
    UserRole.admin => Icons.admin_panel_settings_outlined,
  };
}

class Account {
  const Account({
    required this.id,
    required this.fullName,
    required this.role,
    this.email,
    this.mobile,
    this.isActive = true,
    this.createdAt,
  });

  factory Account.fromJson(Map<String, dynamic> json) => Account(
    id: json['id'] as String,
    fullName: json['full_name'] as String,
    email: json['email'] as String?,
    mobile: json['mobile'] as String?,
    role: UserRole.fromApi(json['role'] as String),
    isActive: json['is_active'] as bool? ?? true,
    createdAt: DateTime.tryParse(json['created_at'] as String? ?? ''),
  );

  final String id;
  final String fullName;
  final String? email;
  final String? mobile;
  final UserRole role;
  final bool isActive;
  final DateTime? createdAt;

  String get contact => email ?? mobile ?? '';

  /// "Dr. Sarah Malik" -> "Sarah"; "Jane Cooper" -> "Jane".
  String get firstName {
    final parts = fullName
        .split(' ')
        .where((p) => p.isNotEmpty && !p.endsWith('.'))
        .toList();
    return parts.isEmpty ? fullName : parts.first;
  }

  String get initials {
    final parts = fullName
        .split(' ')
        .where((p) => p.isNotEmpty && !p.endsWith('.'))
        .toList();
    if (parts.isEmpty) return '?';
    final first = parts.first[0];
    final last = parts.length > 1 ? parts.last[0] : '';
    return (first + last).toUpperCase();
  }
}

class PersonRef {
  const PersonRef({required this.id, required this.fullName});

  factory PersonRef.fromJson(Map<String, dynamic> json) => PersonRef(
    id: json['id'] as String,
    fullName: json['full_name'] as String,
  );

  final String id;
  final String fullName;
}

/// The signed-in person, plus (for patients) their physiotherapist and
/// whether they have acknowledged the advisory.
/// A physiotherapist's own registration and where its review stands.
class Registration {
  const Registration({
    required this.status,
    this.licenceNumber,
    this.councilName,
    this.reviewNote,
  });

  factory Registration.fromJson(Map<String, dynamic> json) => Registration(
    status: json['status'] as String,
    licenceNumber: json['licence_number'] as String?,
    councilName: json['council_name'] as String?,
    reviewNote: json['review_note'] as String?,
  );

  /// "pending", "verified" or "rejected".
  final String status;
  final String? licenceNumber;
  final String? councilName;

  /// Why it was rejected, from the admin.
  final String? reviewNote;

  bool get verified => status == 'verified';
  bool get rejected => status == 'rejected';
}

class SessionUser {
  const SessionUser({
    required this.account,
    this.physiotherapist,
    this.advisoryAcknowledged,
    this.passwordChangeRequired = false,
    this.registration,
  });

  factory SessionUser.fromJson(Map<String, dynamic> json) => SessionUser(
    account: Account.fromJson(json['account'] as Map<String, dynamic>),
    physiotherapist: json['physiotherapist'] == null
        ? null
        : PersonRef.fromJson(json['physiotherapist'] as Map<String, dynamic>),
    advisoryAcknowledged: json['advisory_acknowledged'] as bool?,
    passwordChangeRequired: json['password_change_required'] as bool? ?? false,
    registration: json['registration'] == null
        ? null
        : Registration.fromJson(json['registration'] as Map<String, dynamic>),
  );

  final Account account;
  final PersonRef? physiotherapist;

  /// Physiotherapists only: their registration, as the API reports it.
  final Registration? registration;

  /// True for a physiotherapist an admin has not approved (yet). The app then
  /// shows nothing but the waiting page; the API refuses the rest anyway.
  bool get awaitingApproval =>
      account.role == UserRole.physiotherapist &&
      !(registration?.verified ?? false);

  /// True while the password is a temporary one issued by an admin. Nothing
  /// else in the app opens until the person has chosen their own.
  final bool passwordChangeRequired;

  /// Null for physiotherapists and admins, who are never asked.
  final bool? advisoryAcknowledged;

  /// True while a patient still has to read and acknowledge the advisory.
  bool get needsAdvisory =>
      account.role == UserRole.patient && advisoryAcknowledged == false;

  SessionUser copyWith({bool? advisoryAcknowledged}) => SessionUser(
    account: account,
    physiotherapist: physiotherapist,
    advisoryAcknowledged: advisoryAcknowledged ?? this.advisoryAcknowledged,
    passwordChangeRequired: passwordChangeRequired,
    registration: registration,
  );
}
