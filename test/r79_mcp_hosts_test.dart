import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'REG-284.7 helper redacts token host labels but not path tokens',
    () async {
      const token = 'k7x2m9q4w8e1r5t3y6u0i2o4p8a1s3d5';
      final server = BuddyAgentsServer(
        library: () => AgentLibrary.empty,
        onPropose: (_) => 'proposal',
        servers: () async => [
          McpServerConfig(
            id: 'lambda',
            title: 'Lambda',
            url: 'https://$token.lambda-url.us-east-1.on.aws',
            createdAt: DateTime(2026),
          ),
          McpServerConfig(
            id: 'plain',
            title: 'Notes',
            url: 'https://notes.example.org/mcp',
            createdAt: DateTime(2026),
          ),
          McpServerConfig(
            id: 'modelscope',
            title: 'ModelScope',
            url: 'https://mcp.api-inference.modelscope.net/$token/sse',
            createdAt: DateTime(2026),
          ),
          McpServerConfig(
            id: 'gallery',
            title: 'Gallery',
            url: 'https://$token.lambda-url.us-east-1.on.aws',
            galleryId: 'context7',
            createdAt: DateTime(2026),
          ),
        ],
      );
      final result = await server.callTool('mcp_servers_list', {});
      final rows = (result.structured as Map)['servers'] as List;
      expect((rows[0] as Map)['host'], 'on.aws');
      expect((rows[1] as Map)['host'], 'notes.example.org');
      expect((rows[2] as Map)['host'], 'mcp.api-inference.modelscope.net');
      expect((rows[3] as Map)['host'], '$token.lambda-url.us-east-1.on.aws');
    },
  );
}
