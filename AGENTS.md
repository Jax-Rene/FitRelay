# FitRelay Project Rules

- **Auto-commit, push, and deploy**: This is a personal project. After completing and verifying any code change, automatically commit on `main`, push to `origin/main` to trigger GitHub Actions CI/CD (Android APK release + Tencent Cloud API deployment), wait for the workflow run to finish, and verify the live version endpoint (`https://fitrelay-api.43-155-164-131.sslip.io/v1/app/version`).
- **Verification before pushing**:
  - When `services/api/` changes: run `cd services/api && go test ./...`.
  - When `mobile/` changes: run `cd mobile && ./tool/flutterw analyze` and all non-golden tests (`cd mobile && ./tool/flutterw test $(find test -type f -name '*_test.dart' ! -name 'golden_test.dart' | sort)`).
- **Guardrails**:
  - Never run `--update-goldens` (macOS font rendering differs from CI).
  - Never manually edit `mobile/lib/models/exercise_catalog_data.g.dart` (validated by `scripts/import_exercise_library.py --check`).
