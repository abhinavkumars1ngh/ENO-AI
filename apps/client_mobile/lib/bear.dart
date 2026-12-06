import 'package:flutter/material.dart';

class EnoBear extends StatefulWidget {
  const EnoBear({super.key, this.interactive = false, this.size});
  final bool interactive;
  final double? size;

  @override
  State<EnoBear> createState() => _EnoBearState();
}

class _EnoBearState extends State<EnoBear> {
  int pats = 0;
  @override
  Widget build(BuildContext context) {
    final frame = ['idle', 'happy', 'hearts'][pats];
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
