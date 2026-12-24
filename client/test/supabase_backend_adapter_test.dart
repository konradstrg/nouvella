import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nouvella/core/config/server_config.dart';
import 'package:nouvella/features/widgets_sync/supabase_backend_adapter.dart';

void main() {
  group('SupabaseBackendAdapter.testConnection', () {
    final validConfig = ServerConfig.custom(
      serverUrl: 'https://selfhosted.example.org',
      anonKey: 'sb_publishable_test_key_123456',
    );

    test('returns reachable on HTTP 200 when anonymous sign-ins are enabled',
        () async {
      final mockClient = MockClient((request) async {
        expect(
          request.url.toString(),
          equals('https://selfhosted.example.org/auth/v1/settings'),
        );
        expect(request.headers['apikey'], equals(validConfig.anonKey));
        return http.Response(
          jsonEncode(<String, dynamic>{
            'external': <String, dynamic>{'anonymous_users': true},
          }),
          200,
        );
      });

      final adapter = SupabaseBackendAdapter(
        serverConfig: validConfig,
        httpClient: mockClient,
      );
      final result = await adapter.testConnection(validConfig);

      expect(result.reachable, isTrue);
      expect(result.message, contains('HTTP 200'));
      expect(result.latencyMs, isNotNull);

      await adapter.dispose();
    });

    test('warns when anonymous sign-ins are disabled on server', () async {
      final mockClient = MockClient(
        (_) async => http.Response(
          jsonEncode(<String, dynamic>{
            'external': <String, dynamic>{'anonymous_users': false},
          }),
          200,
        ),
      );

      final adapter = SupabaseBackendAdapter(
        serverConfig: validConfig,
        httpClient: mockClient,
      );
      final result = await adapter.testConnection(validConfig);

      expect(result.reachable, isTrue);
      expect(result.message, contains('anonymous sign-ins'));

      await adapter.dispose();
    });

    test('returns unreachable with snippet on HTTP 401/500 errors', () async {
      final mockClient = MockClient(
        (_) async => http.Response('Invalid API key', 401),
      );

      final adapter = SupabaseBackendAdapter(
        serverConfig: validConfig,
        httpClient: mockClient,
      );
      final result = await adapter.testConnection(validConfig);

      expect(result.reachable, isFalse);
      expect(result.message, contains('HTTP 401'));
      expect(result.message, contains('Invalid API key'));

      await adapter.dispose();
    });

    test('returns unreachable cleanly on network failure', () async {
      final mockClient = MockClient(
        (_) async => throw http.ClientException('Connection refused'),
      );

      final adapter = SupabaseBackendAdapter(
        serverConfig: validConfig,
        httpClient: mockClient,
      );
      final result = await adapter.testConnection(validConfig);

      expect(result.reachable, isFalse);
      expect(result.message, contains('nicht erreichbar'));

      await adapter.dispose();
    });

    test('rejects invalid ServerConfig before making any HTTP call', () async {
      var called = false;
      final mockClient = MockClient((_) async {
        called = true;
        return http.Response('ok', 200);
      });

      final adapter = SupabaseBackendAdapter(
        serverConfig: validConfig,
        httpClient: mockClient,
      );
      final invalidConfig = const ServerConfig(
        serverUrl: 'http://remote.example.org',
        anonKey: 'sb_publishable_test_key_123456',
      );
      final result = await adapter.testConnection(invalidConfig);

      expect(called, isFalse);
      expect(result.reachable, isFalse);
      expect(result.message, contains('HTTPS'));

      await adapter.dispose();
    });
  });
}
