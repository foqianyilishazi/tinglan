import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

String _target(CodeConfig config) {
  final arch = switch (config.targetArchitecture) {
    Architecture.arm64 => 'aarch64',
    Architecture.x64 => 'x86_64',
    Architecture.arm => 'armv7',
    final other => throw UnsupportedError('Rust architecture: $other'),
  };
  return switch (config.targetOS) {
    OS.android when arch == 'armv7' => 'armv7-linux-androideabi',
    OS.android => '$arch-linux-android',
    OS.iOS
        when arch == 'aarch64' &&
            config.iOS.targetSdk == IOSSdk.iPhoneSimulator =>
      'aarch64-apple-ios-sim',
    OS.iOS => '$arch-apple-ios',
    OS.macOS => '$arch-apple-darwin',
    OS.linux => '$arch-unknown-linux-gnu',
    OS.windows => '$arch-pc-windows-msvc',
    final other => throw UnsupportedError('Rust OS: $other'),
  };
}

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  final config = input.config.code;
  final target = _target(config);
  final rust = input.packageRoot.resolve('rust/');
  final targetDir = input.outputDirectoryShared.resolve('cargo/');
  final env = <String, String>{};
  if (config.targetOS == OS.android) {
    final prefix = 'CARGO_TARGET_${target.replaceAll('-', '_').toUpperCase()}';
    final clang = config.cCompiler!.compiler.toFilePath();
    final triple = target.replaceFirst('armv7-', 'armv7a-');
    env['${prefix}_LINKER'] = clang;
    env['${prefix}_RUSTFLAGS'] =
        '-C link-arg=--target=$triple${config.android.targetNdkApi} -C link-arg=-Wl,-z,max-page-size=16384';
  }
  final process = await Process.run(
    'cargo',
    [
      'build',
      '--locked',
      '--lib',
      '--release',
      '--target',
      target,
      '--target-dir',
      targetDir.toFilePath(),
    ],
    workingDirectory: rust.toFilePath(),
    environment: env,
  );
  if (process.exitCode != 0) {
    throw StateError(
      'Cargo failed for $target (check rustup target list --installed):\n${process.stderr}',
    );
  }
  final name = config.targetOS.dylibFileName('openm_core');
  final file = input.outputDirectory.resolve(name);
  await File.fromUri(
    targetDir.resolve('$target/release/$name'),
  ).copy(file.toFilePath());
  output.dependencies.addAll([
    rust.resolve('Cargo.toml'),
    rust.resolve('Cargo.lock'),
    for (final file in Directory.fromUri(
      rust.resolve('src/'),
    ).listSync(recursive: true))
      if (file is File) file.uri,
  ]);
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: 'core/native.dart',
      linkMode: DynamicLoadingBundled(),
      file: file,
    ),
  );
});
