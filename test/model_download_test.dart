import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tend/services/model_catalog_service.dart';

void main() {
  group('ModelCatalogService Downloader Tests', () {
    test('downloadModel supports redirects, HTTP 206 resume, and friendly offline errors', () async {
      expect(
        ModelCatalogService.formatDownloadError(
          const SocketException('Failed host lookup: huggingface.co'),
        ),
        contains('No internet connection'),
      );

      final tmpDir = await Directory.systemTemp.createTemp('tend_dl_test_');
      final payload = List<int>.generate(2048, (i) => i % 251);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/redirect') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, '/file.bin');
          await req.response.close();
          return;
        }
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null && range.startsWith('bytes=')) {
          final start = int.parse(range.substring(6, range.indexOf('-')));
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${payload.length - 1}/${payload.length}',
          );
          req.response.add(payload.sublist(start));
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.add(payload);
        await req.response.close();
      });

      final prevDir = Directory.current;
      try {
        Directory.current = tmpDir;
        final spec = LocalModelSpec(
          id: 'test-dl-model',
          name: 'Test Download Model',
          family: 'Test',
          quantization: 'Q4_K_M',
          badge: 'Test',
          summary: 'Test',
          ramGuidance: 'Test',
          kind: LocalModelKind.llm,
          files: [
            ModelDownloadFile(
              relativePath: 'test_resume.bin',
              url: 'http://127.0.0.1:${server.port}/redirect',
              expectedBytes: payload.length,
            ),
          ],
        );

        final localModelsDir = Directory('${tmpDir.path}/local_models')..createSync(recursive: true);
        final partFile = File('${localModelsDir.path}/test_resume.bin.part');
        partFile.writeAsBytesSync(payload.sublist(0, 512));

        final downloadedPath = await ModelCatalogService.shared.downloadModel(spec);
        final downloaded = File(downloadedPath);
        expect(downloaded.existsSync(), true);
        expect(downloaded.readAsBytesSync(), payload);
      } finally {
        Directory.current = prevDir;
        await server.close(force: true);
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      }
    });
  });
}
