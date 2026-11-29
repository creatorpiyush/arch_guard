import '../bloc/auth_state.dart';
import '../domain/user.dart';

class AuthRepository {
  Future<User> signIn(String name) async => User(name);

  /// Still builds the old bloc state for screens not yet migrated.
  AuthState stateFor(User user) => AuthState(user.name);
}
