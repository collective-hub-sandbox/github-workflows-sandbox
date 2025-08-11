# github-workflows

A collection of reusable GitHub workflows and actions.

## Workflows

<!-- workflows-start -->
|Name|Reference|
|-|-|
|[Bump Version Tag](docs/workflows/bump-tag.md)|`collective-hub/github-workflows/.github/workflows/bump-tag.yaml@main`|
|[Check Release Tags](docs/workflows/check-tag.md)|`collective-hub/github-workflows/.github/workflows/check-tag.yaml@main`|
|[Terraform Security Scan](docs/workflows/terraform-security-scan.md)|`collective-hub/github-workflows/.github/workflows/terraform-security-scan.yml@main`|
<!-- workflows-end -->

## Actions

<!-- actions-start -->
|Name|Reference|
|-|-|
|[PR Comment](docs/actions/pr-comment.md)|`collective-hub/github-workflows/.github/actions/pr-comment@main`|
|[Setup Node](docs/actions/setup-node.md)|`collective-hub/github-workflows/.github/actions/setup-node@main`|
|[Setup Python](docs/actions/setup-python.md)|`collective-hub/github-workflows/.github/actions/setup-python@main`|
<!-- actions-end -->

## Testing Workflows and Actions Locally

You can test workflows and actions locally using [act](https://github.com/nektos/act). Act doesn't support using absolute paths for actions and workflows, so you'll need to use relative paths.

For example, if this repo is is `/Users/me/projects/github-workflows`, and you want to test the `build-amis.yaml` workflow in the `base-ami` repo, you would do the following:

```yaml
# /Users/me/projects/amis/base-ami/.github/workflows/build-amis.yaml

# ...
jobs:
  build-and-push-ami:
    name: Build and Push AMI
    uses: ./../../github-workflows/.github/workflows/build-amis.yaml
# ...
```

```sh
# /Users/me/projects/amis/base-ami

events_file=$(mktemp)
cat <<EOF > $events_file
{
  "pusher": {
    "name": "First Last"
  }
}
EOF

act push \
  --container-architecture linux/amd64 \             # Slower on M-Series mac (it's "emulated"), but more compatible
  -b \                                               # Bind the CWD so the action can make changes to your local repo (useful in some actions)
  -s GITHUB_TOKEN=$(gh auth token) \                 # Generate and use a github token
  --var-file ~/projects/github-workflows/.env.vars \ # .env formatted variables
  --secret-file ~/projects/github-workflows/.env \   # .env formatted secrets
  -e $events_file \                                  # Useful for testing out specific events
  -W .github/workflows/build-amis.yaml               # The workflow file itself
```

Event body documentation can be found [here](https://docs.github.com/en/developers/webhooks-and-events/webhooks/webhook-events-and-payloads).

## Contributing

* Workflow and action file extensions must be `yaml` instead of `yml`
* Workflow and action file names must be kebab-case
* Documention is automatically generated when a PR is submitted
* You may edit the docs in `docs/`, but ensure that the template comments are present. Everything between the template comments will be replaced.
* Always strive for backwards compatability between versions. Ideally, consumers should be able to use `@main` safely to avoid needing to be constantly updated.

### Testing documentation generation locally

This will update your docs locally. Feel free to commit the changes this workflow makes as it will be re-run on PR.

```sh
act pull_request -b --container-architecture linux/amd64 -W ./.github/workflows/generate-workflow-docs.yaml
```
