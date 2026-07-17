import 'dart:convert';
import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/api_client.dart';
import '../../../shared/utils/app_exception.dart';

class NotificationStore
    extends StateNotifier<AsyncValue<List<AppNotification>>> {
  final Ref _ref;
  final int _batchSize;
  int? _cursor;
  Timer? _periodicTimer;
  bool _isInitialized = false;

  NotificationStore(this._ref, {int batchSize = 20})
    : _batchSize = batchSize,
      super(const AsyncValue.loading()) {
    _initialize();
  }

  void _initialize() {
    if (_isInitialized) return;
    _isInitialized = true;
    _startPeriodicRefresh();
  }

  void _startPeriodicRefresh() {
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      refresh(showLoading: false);
    });
  }

  Future<void> refresh({bool showLoading = true}) async {
    if (showLoading && state.isLoading) return;

    if (!showLoading && !state.hasValue) {
      state = const AsyncValue.loading();
    }

    try {
      final dio = _ref.read(dioProvider);
      final response = await dio.get<Map<String, dynamic>>(
        '/notifications/stream',
        queryParameters: {
          'limit': _batchSize,
          if (_cursor != null && _cursor! > 0) 'afterId': _cursor,
        },
      );

      final data = response.data ?? const <String, dynamic>{};
      final items = data['items'] as List<dynamic>? ?? const [];
      final notifications = items
          .whereType<Map<String, dynamic>>()
          .map(AppNotification.fromJson)
          .toList();

      final responseCursor = (data['cursor'] as num?)?.toInt();
      _cursor = responseCursor ?? _maxNotificationId(notifications) ?? _cursor;

      if (state.valueOrNull != null && !showLoading) {
        final existing = state.valueOrNull!;
        final newIds = notifications.map((n) => n.id).toSet();
        final uniqueExisting = existing
            .where((n) => !newIds.contains(n.id))
            .toList();
        state = AsyncValue.data([...notifications, ...uniqueExisting]);
      } else {
        state = AsyncValue.data(notifications);
      }
    } catch (e, st) {
      if (state.valueOrNull == null) {
        state = AsyncValue.error(e, st);
      }
    }
  }

  Future<void> deleteNotification(String id) async {
    try {
      final dio = _ref.read(dioProvider);
      await dio.delete('/notifications/$id');
      removeNotification(id);
    } on DioException catch (e) {
      throw AppException.fromDioError(e);
    } catch (e) {
      throw AppException.fromError(e);
    }
  }

  Future<void> deleteAllNotifications() async {
    try {
      final dio = _ref.read(dioProvider);
      await dio.delete('/notifications/my');
      state = const AsyncValue.data([]);
    } on DioException catch (e) {
      throw AppException.fromDioError(e);
    } catch (e) {
      throw AppException.fromError(e);
    }
  }

  void addNotification(AppNotification notification) {
    final current = state.valueOrNull ?? [];
    if (current.any((n) => n.id == notification.id)) return;
    state = AsyncValue.data([notification, ...current]);
  }

  void updateNotification(String id, AppNotification notification) {
    final current = state.valueOrNull ?? [];
    final index = current.indexWhere((n) => n.id == id);
    if (index == -1) return;
    final updated = [...current];
    updated[index] = notification;
    state = AsyncValue.data(updated);
  }

  void removeNotification(String id) {
    final current = state.valueOrNull ?? [];
    state = AsyncValue.data(current.where((n) => n.id != id).toList());
  }

  void markAsRead(String id) {
    final current = state.valueOrNull ?? [];
    final notification = current.firstWhere(
      (n) => n.id == id,
      orElse: () => throw StateError('Notification not found'),
    );
    if (notification.isRead) return;
    updateNotification(id, notification.copyWith(isRead: true));
  }

  void markAllAsRead() {
    final current = state.valueOrNull ?? [];
    state = AsyncValue.data(
      current.map((n) => n.isRead ? n : n.copyWith(isRead: true)).toList(),
    );
  }

  int get unreadCount {
    return state.valueOrNull?.where((n) => !n.isRead).length ?? 0;
  }

  @override
  void dispose() {
    _periodicTimer?.cancel();
    super.dispose();
  }

  int? _maxNotificationId(List<AppNotification> items) {
    var maxId = -1;
    for (final item in items) {
      final parsed = int.tryParse(item.id);
      if (parsed != null && parsed > maxId) {
        maxId = parsed;
      }
    }
    return maxId >= 0 ? maxId : null;
  }
}

final notificationStoreProvider =
    StateNotifierProvider<NotificationStore, AsyncValue<List<AppNotification>>>(
      (ref) {
        return NotificationStore(ref);
      },
    );

final unreadNotificationCountProvider = Provider<int>((ref) {
  final notifications = ref.watch(notificationStoreProvider);
  return notifications.valueOrNull?.where((n) => !n.isRead).length ?? 0;
});

final notificationBadgeProvider = Provider<String?>((ref) {
  final count = ref.watch(unreadNotificationCountProvider);
  if (count == 0) return null;
  if (count > 99) return '99+';
  return count.toString();
});

class AppNotification {
  final String id;
  final String type;
  final String title;
  final String body;
  final Map<String, dynamic>? data;
  final DateTime createdAt;
  final bool isRead;
  final String? route;

  const AppNotification({
    required this.id,
    required this.type,
    required this.title,
    required this.body,
    this.data,
    required this.createdAt,
    this.isRead = false,
    this.route,
  });

  factory AppNotification.fromJson(Map<String, dynamic> json) {
    final data =
        json['data'] as Map<String, dynamic>? ?? _parsePayloadJson(json);
    final status = json['status']?.toString().trim().toUpperCase();
    return AppNotification(
      id: json['id']?.toString() ?? '',
      type: json['type']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      body: json['message']?.toString() ?? json['body']?.toString() ?? '',
      data: data,
      createdAt:
          DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.now(),
      isRead: json['isRead'] as bool? ?? status == 'READ',
      route: json['route']?.toString() ?? data['route']?.toString(),
    );
  }

  AppNotification copyWith({
    String? id,
    String? type,
    String? title,
    String? body,
    Map<String, dynamic>? data,
    DateTime? createdAt,
    bool? isRead,
    String? route,
  }) {
    return AppNotification(
      id: id ?? this.id,
      type: type ?? this.type,
      title: title ?? this.title,
      body: body ?? this.body,
      data: data ?? this.data,
      createdAt: createdAt ?? this.createdAt,
      isRead: isRead ?? this.isRead,
      route: route ?? this.route,
    );
  }
}

Map<String, dynamic> _parsePayloadJson(Map<String, dynamic> json) {
  final raw = json['payloadJson']?.toString();
  if (raw == null || raw.trim().isEmpty) {
    return const <String, dynamic>{};
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
  } catch (_) {}
  return const <String, dynamic>{};
}
