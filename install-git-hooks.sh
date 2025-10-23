#!/bin/bash
# Install git hooks for conventional commits enforcement

# Script is in repo root, so REPO_ROOT is just the current directory
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOKS_DIR="$REPO_ROOT/.git/hooks"

# Ensure hooks directory exists
if [ ! -d "$HOOKS_DIR" ]; then
    echo "ERROR: Git hooks directory not found at $HOOKS_DIR"
    echo "Are you in a git repository?"
    exit 1
fi

echo "Installing git hooks..."

# Create commit-msg hook
cat > "$HOOKS_DIR/commit-msg" << 'EOF'
#!/bin/bash
commit_msg_file=$1
commit_msg=$(cat "$commit_msg_file")

# Skip if commit message is a merge commit
if echo "$commit_msg" | grep -q "^Merge"; then
    exit 0
fi

# Regex for conventional commits
# Matches: type(scope): description
# or: type: description
# or: type(scope)!: description (breaking change)
conventional_commit_regex='^(feat|fix|docs|style|refactor|perf|test|chore|ci|build|revert)(\(.+\))?(!)?: .{1,}'

if ! echo "$commit_msg" | grep -iqE "$conventional_commit_regex"; then
    echo "❌ ERROR: Commit message does not follow Conventional Commits format"
    echo ""
    echo "Expected format:"
    echo "  type(scope): description"
    echo ""
    echo "Valid types: feat, fix, docs, style, refactor, perf, test, chore, ci, build, revert"
    echo ""
    echo "Examples:"
    echo "  feat(api): add user authentication endpoint"
    echo "  fix(database): resolve connection pooling issue"
    echo "  chore(docker): update Python base image"
    echo "  docs: update README with setup instructions"
    echo ""
    echo "For breaking changes, add '!' after type or scope:"
    echo "  feat(api)!: change authentication method"
    echo ""
    echo "Your commit message:"
    echo "  $commit_msg"
    echo ""
    exit 1
fi

exit 0
EOF

chmod +x "$HOOKS_DIR/commit-msg"

echo "✅ Git hooks installed successfully"
echo ""
echo "Conventional commit format will now be enforced locally."
echo ""
echo "Examples of valid commits:"
echo "  feat(api): add new endpoint"
echo "  fix(auth): resolve token expiration issue"
echo "  docs: update README"
echo ""
echo "See https://www.conventionalcommits.org/ for more details."
