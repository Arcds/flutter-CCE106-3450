import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tigbabao_navigation_app/calculator_screen.dart';
import 'package:tigbabao_navigation_app/dashboard_page.dart';
import 'package:tigbabao_navigation_app/login_screen.dart';
import 'package:tigbabao_navigation_app/register_screen.dart';
import 'package:tigbabao_navigation_app/social_media/create_post_sheet.dart';
import 'package:tigbabao_navigation_app/social_media/post_card.dart';
import 'package:tigbabao_navigation_app/social_media/social_media.dart';

Future<void> createPost(
  WidgetTester tester,
  String caption,
  String imageUrl,
) async {
  await tester.tap(find.byType(FloatingActionButton));
  await tester.pumpAndSettle();

  final fields = find.descendant(
    of: find.byType(CreatePostSheet),
    matching: find.byType(TextField),
  );

  await tester.enterText(fields.at(0), caption);
  await tester.enterText(fields.at(1), imageUrl);
  await tester.tap(find.widgetWithText(ElevatedButton, 'Submit Post'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('login screen validates email and password and opens register',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));

    await tester.tap(find.widgetWithText(ElevatedButton, 'Login'));
    await tester.pump();

    expect(find.text('Enter your email address.'), findsOneWidget);
    expect(find.text('Enter your password.'), findsOneWidget);

    await tester.tap(find.text('Create an account'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ElevatedButton, 'Register'), findsOneWidget);
  });

  testWidgets('register screen blocks invalid email and mismatched passwords',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: RegisterScreen()));

    final registerFields = find.byType(TextFormField);
    expect(registerFields, findsNWidgets(3));

    await tester.enterText(registerFields.at(0), 'invalid-email');
    await tester.enterText(registerFields.at(1), '12345');
    await tester.enterText(registerFields.at(2), '54321');
    await tester.tap(find.widgetWithText(ElevatedButton, 'Register'));
    await tester.pump();

    expect(find.text('Enter a valid email address.'), findsOneWidget);
    expect(find.text('Use at least 6 characters.'), findsOneWidget);
    expect(find.text('Passwords do not match.'), findsOneWidget);
  });

  testWidgets('dashboard displays signed-in email and module buttons',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: DashboardPage(username: 'student@example.com'),
      ),
    );

    expect(find.text('Welcome, student@example.com!'), findsOneWidget);
    expect(find.text('Manage Student Records'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Upload Image'), 200);
    expect(find.text('Upload Image'), findsOneWidget);
  });

  testWidgets('calculator performs arithmetic operations', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: CalculatorScreen()));

    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));

    await tester.enterText(fields.at(0), '10');
    await tester.enterText(fields.at(1), '5');
    await tester.tap(find.widgetWithText(ElevatedButton, '+'));
    await tester.pump();

    expect(find.text('15.0'), findsOneWidget);
  });

  testWidgets('social post, like, and comment work with signed-in label',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SocialMediaPage(username: 'student@example.com'),
      ),
    );

    expect(find.text('JohnDoe'), findsOneWidget);

    await createPost(
      tester,
      'Test post',
      'https://picsum.photos/id/20/600/400',
    );

    expect(find.text('Test post'), findsOneWidget);
    expect(find.text('student@example.com'), findsOneWidget);

    final postCard = find.ancestor(
      of: find.text('Test post'),
      matching: find.byType(PostCard),
    );

    await tester.tap(
      find.descendant(of: postCard, matching: find.text('Like')),
    );
    await tester.pump();
    expect(
      find.descendant(of: postCard, matching: find.text('Liked')),
      findsOneWidget,
    );

    await tester.drag(find.byType(ListView), const Offset(0, -150));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(of: postCard, matching: find.byType(TextField)),
      'Nice post',
    );
    await tester.tap(
      find.descendant(of: postCard, matching: find.byIcon(Icons.send)),
    );
    await tester.pump();

    expect(find.text('Nice post'), findsOneWidget);
    expect(find.text('1 Comments'), findsOneWidget);
  });
}
