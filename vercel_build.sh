#!/bin/bash
set -e

echo "=== QORT Vercel Build ==="

FLUTTER_VERSION="3.41.6"

if [ -d "flutter" ] && [ -f "flutter/bin/flutter" ]; then
  echo "✓ Flutter SDK rastas cache'e"
  cd flutter
  git fetch --tags
  git checkout $FLUTTER_VERSION
  cd ..
else
  echo "→ Flutter $FLUTTER_VERSION klonuojam..."
  rm -rf flutter
  git clone https://github.com/flutter/flutter.git --depth 1 -b $FLUTTER_VERSION
fi

export PATH="$PATH:$(pwd)/flutter/bin"

echo "=== Flutter versija ==="
flutter --version

# GEMINI_API_KEY čia NENAUDOJAMAS: viskas, kas patenka į web build'ą, yra vieša.
# Gemini raktas laikomas tik Supabase secrets (edge funkcijos), žr. .env.example.

flutter config --enable-web

echo "=== Pub get ==="
flutter pub get

echo "=== Build web release ==="
flutter build web --release

echo "=== Build complete! ==="
