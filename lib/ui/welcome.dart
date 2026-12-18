import 'dart:math' as math;
import 'package:flutter/material.dart';

import 'style.dart';

class Welcome extends StatelessWidget {
  const Welcome({
    super.key,
    required this.onImport,
    this.onSearch,
    this.searchLabel = '搜索在线音乐',
  });
  final VoidCallback? onImport;
  final VoidCallback? onSearch;
  final String searchLabel;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final wide = bounds.maxWidth >= 580;
      final compact = !wide && bounds.maxHeight < 560;
      final size = math.min(
        wide ? 380.0 : 330.0,
        bounds.maxWidth * (wide ? .50 : .94),
      );
      final art = ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: math.min(80, size * .8),
          maxHeight: size * .8,
        ),
        child: Container(
          width: size,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(30),
            image: const DecorationImage(
              image: AssetImage('assets/brand/tide.jpg'),
              fit: BoxFit.cover,
            ),
          ),
        ),
      );
      final copy = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: wide
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          Text(
            '从一首歌开始',
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style: context.type.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '选择设备里的音乐，离线也能听。\n只保存应用内副本，不会上传原文件。',
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style: context.type.bodyMedium?.copyWith(
              height: 1.7,
              color: context.colors.onSurfaceVariant,
            ),
          ),
          SizedBox(height: compact ? 16 : 28),
          FilledButton.icon(
            onPressed: onImport,
            icon: const Icon(Icons.add_rounded),
            label: Text(onImport == null ? '正在导入…' : '导入本地音乐'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 16),
              textStyle: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (onSearch != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton.icon(
                onPressed: onSearch,
                icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                iconAlignment: IconAlignment.end,
                label: Text(searchLabel),
              ),
            ),
        ],
      );
      // Give the actions their natural height first. Only the artwork shrinks;
      // very large text can still scroll once the sleeve reaches its minimum.
      return CustomScrollView(
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: compact ? 10 : 20),
              child: wide
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        art,
                        const SizedBox(width: 32),
                        Flexible(child: copy),
                      ],
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(child: art),
                        SizedBox(height: compact ? 16 : 28),
                        copy,
                      ],
                    ),
            ),
          ),
        ],
      );
    },
  );
}
