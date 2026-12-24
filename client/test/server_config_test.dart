import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/core/config/server_config.dart';

void main() {
  group('ServerConfig validation and self-hosting flow', () {
    const validAnonKey = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.example-anon-key';

    test('bundledDefault returns null when no dart-defines are provided', () {
      expect(ServerConfig.bundledDefault(), isNull);
    });

    test('accepts HTTPS self-hosted Supabase URL and strips trailing slashes', () {
      final config = ServerConfig.custom(
        serverUrl: 'https://supabase.my-family.example///',
        anonKey: validAnonKey,
      );

      expect(config.normalizedUrl, equals('https://supabase.my-family.example'));
      expect(config.isCustom, isTrue);
    });

    test('allows HTTP only for local development hosts', () {
      expect(
        ServerConfig.validate(
          serverUrl: 'http://127.0.0.1:54321',
          anonKey: validAnonKey,
        ),
        isNull,
      );
      expect(
        ServerConfig.validate(
          serverUrl: 'http://localhost:54321',
          anonKey: validAnonKey,
        ),
        isNull,
      );
      expect(
        ServerConfig.validate(
          serverUrl: 'http://10.0.2.2:54321',
          anonKey: validAnonKey,
        ),
        isNull,
      );
    });

    test('rejects insecure HTTP for remote hosts', () {
      expect(
        () => ServerConfig.custom(
          serverUrl: 'http://relay.example.org',
          anonKey: validAnonKey,
        ),
        throwsA(isA<ServerConfigValidationException>()),
      );
    });

    test('rejects Supabase dashboard URL instead of API URL', () {
      expect(
        ServerConfig.validate(
          serverUrl: 'https://supabase.com/dashboard/project/abc123',
          anonKey: validAnonKey,
        ),
        contains('Project API URL'),
      );
    });

    test('rejects URLs containing embedded credentials', () {
      expect(
        ServerConfig.validate(
          serverUrl: 'https://user:pass@relay.example.org',
          anonKey: validAnonKey,
        ),
        isNotNull,
      );
    });

    test('rejects empty, too short, or whitespace-containing anon keys', () {
      expect(
        ServerConfig.validate(
          serverUrl: 'https://relay.example.org',
          anonKey: '',
        ),
        isNotNull,
      );
      expect(
        ServerConfig.validate(
          serverUrl: 'https://relay.example.org',
          anonKey: 'short-key',
        ),
        isNotNull,
      );
      expect(
        ServerConfig.validate(
          serverUrl: 'https://relay.example.org',
          anonKey: 'key with spaces inside it 123456',
        ),
        isNotNull,
      );
    });

    test('InMemoryServerConfigStore starts null, saves config, and clears cleanly',
        () async {
      final store = InMemoryServerConfigStore();
      expect(await store.load(), isNull);

      final custom = ServerConfig.custom(
        serverUrl: 'https://selfhosted.example.org',
        anonKey: validAnonKey,
      );
      await store.save(custom);
      expect(await store.load(), equals(custom));

      final cleared = await store.clear();
      expect(cleared, isNull);
      expect(await store.load(), isNull);
    });

    test('InMemoryServerConfigStore falls back to bundled default when provided',
        () async {
      final bundled = ServerConfig(
        serverUrl: 'https://community.example.org',
        anonKey: validAnonKey,
        isCustom: false,
      );
      final store = InMemoryServerConfigStore(
        bundledDefaultProvider: () => bundled,
      );

      expect(await store.load(), equals(bundled));

      final custom = ServerConfig.custom(
        serverUrl: 'https://selfhosted.example.org',
        anonKey: validAnonKey,
      );
      await store.save(custom);
      expect(await store.load(), equals(custom));

      final restored = await store.clear();
      expect(restored, equals(bundled));
    });
  });
}
