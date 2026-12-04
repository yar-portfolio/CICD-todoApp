# Troubleshooting

This guide covers recurring configuration and pipeline issues encountered while setting up the GitLab CI/CD implementation. Logs, Terraform plans and GitLab job artifacts should be used to confirm the cause before making changes.

## GitHub and GitLab histories diverge

The public portfolio code is maintained on GitHub in `gitlab-ci`, while GitLab executes its own `main` branch.

A push rejected with `non-fast-forward` means the target branch contains commits not present in the source history.

- Check both remotes with `git remote -v` and inspect their histories before pushing.
- Publish normal updates using `git push origin gitlab-ci`, `git fetch gitlab` and `git push gitlab gitlab-ci:main`.
- Do not automatically use `--force` to solve a history mismatch. Back up the target branch before a deliberate history replacement; use `--force-with-lease` only after reviewing the impact.

## Terraform authentication fails

Run `aws sts get-caller-identity` to confirm the AWS identity used for local Terraform operations.

Local Terraform provisioning needs credentials permitted to create the infrastructure. GitLab jobs use temporary AWS credentials through the IAM instance profile attached to the EC2 Runner, not permanent access keys stored as GitLab variables.

## S3 backend initialization fails

Check that `bootstrap/` has been applied, the state bucket exists and the backend bucket name matches its Terraform output.

From `terraform/`, run `terraform init -backend-config="bucket=BUCKET_NAME"` using the existing bucket. The execution identity needs access to the state object and S3 lockfile.

An `Invalid bucket name ""` error in GitLab usually means `TF_STATE_BUCKET` is unset or unavailable to the scheduled job. Verify the variable's name, environment scope, protected status and branch access.

## Terraform input values differ between local and CI runs

The main configuration requires `admin_cidr` and `tf_state_bucket`.

- Set `admin_cidr` in the local `terraform.tfvars` file.
- Set `TF_VAR_admin_cidr` to the **same CIDR** in GitLab CI/CD Variables.
- Set `TF_STATE_BUCKET` to the bootstrap bucket name. The drift job passes it to `TF_VAR_tf_state_bucket` and the S3 backend.
- Keep any non-default Terraform input values identical between the original deployment and the drift-check environment.

Different input values can produce planned changes even when no resource was manually modified.

## Ansible setup script exits successfully but Runner remains offline

Run `bash scripts/setup-ansible.sh` from the project root after Terraform has been applied.

The script must complete inventory generation, the SSH connection, repository update, inventory upload **and** `ansible-playbook playbooks/site.yml`. A successful `cloud-init status --wait` alone does not mean Ansible ran.

Check the setup output for `Running Ansible Playbook` and `GitLab Runner configured successfully!`. Then verify the Runner shows **Online** in GitLab.

## SSH or Ansible connection fails

- Verify `ansible_controller_public_ip` and `gitlab_runner_private_ip` from Terraform outputs.
- Load the SSH key into the local SSH agent: `ssh-add ~/.ssh/todo-app-key.pem`.
- Check the key with `ssh-add -l` and ensure agent forwarding is enabled.
- Verify security groups permit the required SSH paths between the local machine, Ansible Controller and Runner.
- Verify the Ansible Controller has finished `cloud-init` and can reach the Runner's private IP.

The setup script uses SSH agent forwarding; the private SSH key is not copied onto the Ansible Controller.

## GitLab Runner registration fails

The Runner object is created in GitLab first, with the `aws`, `docker` and `ec2` tags. The setup script accepts the GitLab Runner authentication token beginning with `glrt-`.

If Runner status is **Never contacted** or **Offline**:

- Check `sudo systemctl status gitlab-runner` on the Runner instance.
- Run `sudo gitlab-runner verify --config /etc/gitlab-runner/config.toml`.
- Inspect `sudo journalctl -u gitlab-runner -n 50 --no-pager`.
- Confirm that `/etc/gitlab-runner/config.toml` contains a `[[runners]]` section.
- Confirm the project assignment, token, tag matching and registration step in Ansible logs.

The Ansible registration task uses `no_log: true` so the token does not appear in the job output. Do not commit the Runner authentication token.

## AWS credentials are unavailable inside a Docker job

Use `aws sts get-caller-identity` inside the failing GitLab job.

Check that the EC2 Runner has its IAM instance profile attached, IMDSv2 is enabled and the metadata response hop limit is `2`. Docker containers need a working path to the EC2 metadata endpoint to obtain temporary credentials.

If an operation fails with `AccessDenied`, verify the specific IAM permission, including ECR, ECS, `iam:PassRole` and S3 access as applicable.

## Docker-in-Docker fails

The GitLab Runner Docker executor requires privileged mode for Docker-in-Docker, and the Docker client/service must share TLS certificates via `/certs/client`.

Check `/etc/gitlab-runner/config.toml`, then restart the Runner with `sudo systemctl restart gitlab-runner` if its configuration changes.

## SonarQube Cloud analysis fails

Verify `SONAR_TOKEN`, `SONAR_ORGANIZATION`, `SONAR_PROJECT_KEY`, network access, compiled Java classes and reports passed from previous jobs.

If the Quality Gate returns `Organization is not allowed to access data from non main branches`, inspect the project's main branch in SonarQube Cloud. An existing project originally configured for the GitHub Actions implementation may treat GitLab `main` as a secondary branch. Use a suitable project/plan configuration for the GitLab implementation and update the GitLab variables after confirming it is set up.

## ECR push or ECS deployment fails

Verify the ECR repository URI, AWS region and AWS identity. For Docker failures, check Docker-in-Docker TLS configuration and ECR authentication.

For ECS failures, inspect `scripts/deploy-ecs.sh`, the rendered task definition, ECS service events and CloudWatch logs. Check ECS task execution role permissions, image availability, task health and ALB forwarding to port `8080`.

The initial Terraform task definition references `latest`; the first successful pipeline publishes its image with the GitLab pipeline number and updates ECS to a new revision.

## Drift-check job does not run

- Ensure the GitLab Pipeline Schedule targets `main` and is enabled.
- Add a **CI/CD variable** `DRIFT_CHECK=true` to the schedule (not a pipeline input).
- Verify that the job's rule matches `CI_PIPELINE_SOURCE=schedule` and `DRIFT_CHECK=true`.
- Verify the self-hosted Runner is online and has the `aws`, `docker` and `ec2` tags.

The dedicated drift schedule skips ordinary application jobs. A normal push does not run the drift job.

## Retry still reports old drift

Retrying a job reuses the **original pipeline commit SHA**. It does not automatically fetch a newer commit after a Terraform fix.

To check the updated code, create a fresh run from **Build → Pipeline schedules → Run**, or use **Build → Pipelines → New pipeline** for a normal manual application pipeline.

## Terraform drift is reported for ECS subnets

If Terraform proposes updating `aws_ecs_service.todo` network subnets, compare the deployed ECS subnet list with Terraform's `local.alb_subnet_ids`.

The ECS service and ALB are configured to use matching subnets. A plan based on an older commit or mismatched environment can still report changes. Confirm the job's commit SHA and inspect the plan before any `terraform apply`.

## Terraform wants to replace the Ansible Controller

A plan that shows `user_data` forcing EC2 replacement can be caused by a real user-data change or by different CRLF/LF line endings in a template.

Check the plan and line endings. Normalizing `*.sh` and `*.tftpl` to LF can prevent unwanted differences. Do not automatically apply EC2 replacement or ignore all user-data changes: `user_data_replace_on_change = true` intentionally reacts to user-data modifications.

## First drift check has no previous S3 status

The script reads `s3://$TF_STATE_BUCKET/todoapp/gitlab-ci/drift-status.txt` and starts with `PREVIOUS_STATUS=UNKNOWN`.

An S3 404 on the first run means no previous status has been recorded. After a successful Slack notification, the script saves the new status in S3. An `AccessDenied` error is different and should be investigated.

## Drift-check job fails or reports changes

Review `terraform/drift-report.txt` in the GitLab job artifacts. It is retained for seven days.

- Exit code `0` — no changes, `SUCCESS`.
- Exit code `1` — Terraform execution error, `FAILURE`.
- Exit code `2` — planned changes detected, `DRIFT`.

A job can succeed while reporting `DRIFT`: this means the check worked, not that the infrastructure matches the configuration. The pipeline does not automatically run `terraform apply`.

## Slack notification is missing

- Verify `SLACK_WEBHOOK_URL` is set and accessible to the scheduled job.
- Check that the current status **differs** from the previous status in S3; identical statuses intentionally produce no message.
- Verify S3 read/write permissions for `todoapp/gitlab-ci/drift-status.txt`.
- Review the output of `scripts/notify-drift.sh` for errors from `curl` or `aws s3 cp`.
- Check that the notification script contains the message preparation, Slack HTTP request and S3 status update steps.

The script saves the new status only after the Slack request succeeds. Errors in notification or state storage should be treated as job failures.

For a syntax-only check, run `bash -n scripts/notify-drift.sh`. Running the script manually without `PLAN_EXIT_CODE`, `TF_STATE_BUCKET`, `SLACK_WEBHOOK_URL` and `CI_PIPELINE_URL` does not reproduce the GitLab environment.

## Security check before publication

Never commit AWS access keys, GitLab Runner tokens, SonarQube tokens, Slack webhook URLs, private SSH keys, `terraform.tfvars` or Terraform state files. Keep sensitive values in the corresponding GitLab Variables or local secure environment.
