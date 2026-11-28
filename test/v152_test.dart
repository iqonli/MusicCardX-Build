import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/font_style.dart';

void main() {
  final variable = <String,dynamic>{'axes':[{'tag':'wght','min':100,'max':900,'default':400}]};
  test('variable font preserves each existing weight independently', () {
    final a=<String,dynamic>{'weight':320};
    final b=<String,dynamic>{'weight':750};
    applySelectedFont(a,'new',variable);
    applySelectedFont(b,'new',variable);
    expect(a['weight'],320);
    expect(b['weight'],750);
    expect(a['font'],b['font']);
  });
  test('static font uses its actual weight', () {
    final a=<String,dynamic>{'weight':320};
    applySelectedFont(a,'bold',{'weight':700,'subfamily':'Bold','family':'Example'});
    expect(a['weight'],700);
  });
  test('insufficient prior information falls back to 500', () {
    final a=<String,dynamic>{};
    applySelectedFont(a,'new',variable);
    expect(a['weight'],500);
  });
}
