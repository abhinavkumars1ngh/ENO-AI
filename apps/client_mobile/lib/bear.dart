import 'package:flutter/material.dart';

enum BearPose {
  neutral('neutral'),
  happy('happy'),
  waving('waving'),
  listening('listening'),
  thinking('thinking'),
  relaxing('relaxing'),
  sleepy('sleepy'),
  reading('reading'),
  exercising('exercising'),
  encouraging('encouraging'),
  celebrating('celebrating'),
  sitting('sitting');

  const BearPose(this.assetName);
  final String assetName;
}

class EnoBear extends StatefulWidget {
  const EnoBear({
    super.key,
    this.interactive = false,
    this.size,
    this.pose,
  });
  final bool interactive;
  final double? size;
  final BearPose? pose;

  @override
  State<EnoBear> createState() => _EnoBearState();
}

class _EnoBearState extends State<EnoBear> {
  int pats = 0;
  @override
  Widget build(BuildContext context) {
    final frame = widget.pose != null && pats == 0
        ? widget.pose!.assetName
        : ['idle', 'happy', 'hearts'][pats];
    final dimension = widget.size ?? (widget.interactive ? 160 : 96);
    final image = Image.asset(
      'assets/bear/$frame.png',
      width: dimension,
      height: dimension,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.none,
      excludeFromSemantics: true,
    );
    if (!widget.interactive) return image;
    return Semantics(
      label: 'Pat ENO',
      value: ['Resting', 'ENO smiles', 'ENO sends hearts'][pats],
      button: true,
      child: GestureDetector(
        onTap: () => setState(() => pats = pats % 2 + 1),
        child: image,
      ),
    );
  }
}
