import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musiccardx/fonts.dart';
import 'package:musiccardx/image_viewer.dart';

void main() {
  test('table font name uses family without face attributes', () {
    final repo = FontRepository.instance;
    final previous = repo.local;
    try {
      repo.local = [{'id':'face','family':'Example','fullName':'Example Medium Italic'}];
      expect(repo.name('face'), 'Example');
      expect(repo.name('missing'), 'missing');
    } finally { repo.local = previous; }
  });
  testWidgets('input preview opens immediately and waits for the new image', (t) async {
    final gate = Completer<ui.Image>();
    await t.pumpWidget(MaterialApp(home:PendingCardImageViewer(load:()=>gate.future)));
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    final recorder=ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.blue,BlendMode.src);
    final picture=recorder.endRecording();
    final image=await t.runAsync(()=>picture.toImage(20,20));
    picture.dispose();
    gate.complete(image!);
    await t.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(CardImageViewer),findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
