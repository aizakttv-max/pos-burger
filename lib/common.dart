import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'data.dart';

const supabaseUrl = 'https://wluhuofutoeryhgzdxyv.supabase.co';
const supabaseKey = 'sb_publishable_rDw4WEcp_DFvd4V3A0S_1g_3aUUoKY_';

final money = NumberFormat.currency(symbol: 'Bs ', decimalDigits: 2);
void snack(BuildContext c, String m) =>
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));

/// role: 'cajero' (app de Windows) o 'admin' (app del celular).
Future<void> startApp(
    {required String role, required Widget Function(DataRowMap profile) home}) async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey);
  runApp(MaterialApp(
    title: 'POS',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: Colors.deepOrange, useMaterial3: true),
    home: StreamBuilder<AuthState>(
      stream: db.auth.onAuthStateChange,
      builder: (_, __) => db.auth.currentSession == null
          ? const LoginScreen()
          : FutureBuilder<DataRowMap>(
              future: myProfile(),
              builder: (_, s) {
                if (s.hasError) {
                  return Notice('No se pudo cargar tu perfil: ${s.error}');
                }
                if (!s.hasData) {
                  return const Scaffold(body: Center(child: CircularProgressIndicator()));
                }
                final p = s.data!;
                if (p['role'] != role) {
                  return Notice(role == 'admin'
                      ? 'Esta app es solo para el administrador.'
                      : 'Esta app es solo para cajeros.');
                }
                return home(p);
              }),
    ),
  ));
}

class Notice extends StatelessWidget {
  final String text;
  const Notice(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(text, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: () => db.auth.signOut(), child: const Text('Cerrar sesión')),
          ]),
        ),
      );
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginState();
}

class _LoginState extends State<LoginScreen> {
  final user = TextEditingController(), pass = TextEditingController();
  Future<void> login() async {
    try {
      await db.auth.signInWithPassword(email: userToEmail(user.text), password: pass.text);
    } on AuthException {
      if (mounted) snack(context, 'Usuario o contraseña incorrectos');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: user, autocorrect: false,
                    decoration: const InputDecoration(labelText: 'Usuario')),
                TextField(controller: pass, obscureText: true,
                    decoration: const InputDecoration(labelText: 'Contraseña'),
                    onSubmitted: (_) => login()),
                const SizedBox(height: 16),
                FilledButton(onPressed: login, child: const Text('Entrar')),
              ]),
            ),
          ),
        ),
      );
}
