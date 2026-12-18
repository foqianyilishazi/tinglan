import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'record_sleeve.dart';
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
      final wide = bounds.maxWidth >= 600;
      final compact = !wide && bounds.maxHeight < 560;
      final size = math.min(
        wide ? 260.0 : (compact ? 126.0 : 210.0),
        bounds.maxWidth * (wide ? .30 : .55),
      );
      final art = FittedBox(
        fit: BoxFit.scaleDown,
        child: RecordSleeve(
          size: size,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(size * .10),
            child: Image.asset(
              'assets/brand/tide.jpg',
              fit: BoxFit.cover,
              alignment: const Alignment(0, -.24),
              excludeFromSemantics: true,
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
            style: TextStyle(
              fontSize: wide ? 34 : 26,
              height: 1.25,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '将音乐副本存入听澜，离线也能听。\n原文件不会被移动或上传。',
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style: context.type.bodyMedium?.copyWith(
              fontSize: wide ? 16 : 14,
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
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 28 : 20,
                vertical: 15,
              ),
              textStyle: context.type.labelLarge?.copyWith(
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
      // Scale the whole record, not the cover and vinyl independently, when
      // the available height shrinks. Keep the actions at their natural size.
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
                        const SizedBox(width: 48),
                        Flexible(child: copy),
                      ],
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(child: art),
                        SizedBox(height: compact ? 22 : 34),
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
