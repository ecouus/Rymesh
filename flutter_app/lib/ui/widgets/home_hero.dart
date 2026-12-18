import 'package:material_ui/material_ui.dart';

class HomeHero extends StatelessWidget {
  const HomeHero({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final face = dark ? const Color(0xff1a1a19) : const Color(0xfff3f3f3);
    final side = dark ? const Color(0xff121211) : const Color(0xffe3e3e3);
    final shade = dark
        ? const Color.fromRGBO(11, 11, 10, .55)
        : const Color.fromRGBO(10, 10, 10, .06);
    final media = MediaQuery.of(context);
    final height = media.size.height - media.viewInsets.bottom;
    if (height < 560) return const SizedBox.shrink();
    final fontSize = (media.size.width * .145).clamp(46.0, 104.0);
    return ExcludeSemantics(
      child: IgnorePointer(
        child: Center(
          child: Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 1 / 520)
              ..rotateX(18 * 3.141592653589793 / 180),
            child: Text(
              'Rymesh',
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w800,
                letterSpacing: -.01 * fontSize,
                height: 1.1,
                color: face,
                shadows: [
                  for (var i = 1; i <= 7; i++)
                    Shadow(offset: Offset(0, i.toDouble()), color: side),
                  Shadow(
                    offset: const Offset(0, 14),
                    blurRadius: 16,
                    color: shade,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
