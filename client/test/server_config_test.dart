import 'package:flutter_test/flutter_test.dart';
import 'package:nouvella/core/config/server_config.dart';

void main() {
  group('ServerConfig validation', () {
    const validAnonKey = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.example-anon-key';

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

    test('InMemoryServerConfigStore saves custom config and resets to default', () async {
      final store = InMemoryServerConfigStore();
      final initial = await store.load();
      expect(initial.isCustom, isFalse);

      final custom = ServerConfig.custom(
        serverUrl: 'https://selfhosted.example.org',
        anonKey: validAnonKey,
      );
      await store.save(custom);
      expect(await store.load(), equals(custom));

      final reset = await store.resetToDefault();
      expect(reset.isCustom, isFalse);
      expect(await store.load(), equals(ServerConfig.defaults()));
    });
  });
}
