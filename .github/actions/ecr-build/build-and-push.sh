#!/bin/bash
# Builds a Docker image and pushes it to ECR using buildx with registry caching.
#
# Required environment variables:
#   REPOSITORY_URL         - ECR repository URL (without tag)
#   DOCKER_TAG             - Tag to apply to the built image
#
# Optional environment variables:
#   CACHE_REPOSITORY_URL   - ECR cache repository URL (enables registry caching)
#   DOCKERFILE             - Path to Dockerfile (default: ./Dockerfile)
#   BUILD_CONTEXT          - Docker build context path (default: .)
#   EXTRA_BUILD_ARGS       - Additional build args (newline-separated KEY=VALUE)
#   PLATFORM               - Docker platform (e.g., linux/arm64). Omit for builder default.
#   SKIP_CACHE             - Set to "true" to disable registry caching
#   AWS_REGION             - AWS region for ECR login (default: us-east-1)
#   SKIP_LOGIN             - Set to "true" to skip ECR login (if already authenticated)
#
# Outputs (via GITHUB_OUTPUT if set):
#   image                  - Full image URI with tag (REPO:TAG)
set -eo pipefail

for var in REPOSITORY_URL DOCKER_TAG; do
  if [ -z "${!var}" ]; then
    echo "Error: $var is required but not set." >&2
    exit 1
  fi
done

DOCKERFILE="${DOCKERFILE:-./Dockerfile}"
BUILD_CONTEXT="${BUILD_CONTEXT:-.}"
AWS_REGION="${AWS_REGION:-us-east-1}"
SKIP_CACHE="${SKIP_CACHE:-false}"
SKIP_LOGIN="${SKIP_LOGIN:-false}"

IMAGE="${REPOSITORY_URL}:${DOCKER_TAG}"

echo "Building image: $IMAGE"
echo "  Dockerfile:    $DOCKERFILE"
echo "  Build context: $BUILD_CONTEXT"

# Login to ECR
if [ "$SKIP_LOGIN" != "true" ]; then
  echo "Logging into ECR..."
  aws ecr get-login-password --region "$AWS_REGION" | \
    docker login --username AWS --password-stdin "${REPOSITORY_URL%%/*}"
fi

# Datadog source tracking build args
BUILD_ARGS=""
if git rev-parse --git-dir > /dev/null 2>&1; then
  ORIGIN_URL=$(git config --get remote.origin.url 2>/dev/null || true)
  COMMIT_SHA=$(git rev-parse HEAD 2>/dev/null || true)
  [ -n "$ORIGIN_URL" ] && BUILD_ARGS="$BUILD_ARGS --build-arg DD_GIT_REPOSITORY_URL=$ORIGIN_URL"
  [ -n "$COMMIT_SHA" ] && BUILD_ARGS="$BUILD_ARGS --build-arg DD_GIT_COMMIT_SHA=$COMMIT_SHA"
fi

# Extra build args
if [ -n "$EXTRA_BUILD_ARGS" ]; then
  while IFS= read -r arg; do
    [ -n "$arg" ] && BUILD_ARGS="$BUILD_ARGS --build-arg $arg"
  done <<< "$EXTRA_BUILD_ARGS"
fi

# Platform flag
PLATFORM_FLAG=""
if [ -n "$PLATFORM" ]; then
  PLATFORM_FLAG="--platform $PLATFORM"
fi

# Cache flags
CACHE_FLAGS=""
if [ "$SKIP_CACHE" != "true" ] && [ -n "$CACHE_REPOSITORY_URL" ]; then
  CACHE_TAG="${CACHE_REPOSITORY_URL}:cache-${DOCKER_TAG}"
  CACHE_FALLBACK_TAG="${CACHE_FALLBACK_TAG:-cache-main}"
  CACHE_FLAGS="--cache-from type=registry,ref=${CACHE_REPOSITORY_URL}:${CACHE_FALLBACK_TAG}"
  CACHE_FLAGS="$CACHE_FLAGS --cache-from type=registry,ref=$CACHE_TAG"
  CACHE_FLAGS="$CACHE_FLAGS --cache-to type=registry,ref=$CACHE_TAG,mode=max,image-manifest=true,oci-mediatypes=true"
fi

docker buildx build \
  --push \
  --tag "$IMAGE" \
  $PLATFORM_FLAG \
  --provenance false \
  $CACHE_FLAGS \
  $BUILD_ARGS \
  -f "$DOCKERFILE" \
  "$BUILD_CONTEXT"

echo ""
echo "Successfully built and pushed: $IMAGE"

# Set GitHub Actions output if available
if [ -n "$GITHUB_OUTPUT" ]; then
  echo "image=$IMAGE" >> "$GITHUB_OUTPUT"
fi
