#!/usr/bin/env bash

set -euo pipefail

# STEP 1: Project paths
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TF_DIR="$ROOT/terraform"
SSH_KEY="$HOME/.ssh/todo-app-key.pem"

REPO_URL="https://github.com/yar-portfolio/CICD-todoApp.git"
REMOTE_DIR="/home/ubuntu/CICD-todoApp"


# STEP 2: Read IP addresses from Terraform
echo "Reading Terraform outputs..."

ANSIBLE_IP=$(terraform -chdir="$TF_DIR" output -raw ansible_controller_public_ip)
RUNNER_IP=$(terraform -chdir="$TF_DIR" output -raw gitlab_runner_private_ip)

echo "Ansible Controller: $ANSIBLE_IP"
echo "GitLab Runner: $RUNNER_IP"


# STEP 3: Generate Ansible inventory
echo "Generating Ansible inventory..."

TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$TEMP_DIR"; unset GITLAB_RUNNER_TOKEN' EXIT

cat > "$TEMP_DIR/hosts.ini" <<EOF
[gitlab_runners]
gitlab-runner ansible_host=$RUNNER_IP

[all:vars]
ansible_user=ubuntu
ansible_python_interpreter=/usr/bin/python3
ansible_ssh_common_args='-o StrictHostKeyChecking=accept-new'
EOF


# STEP 4: Check SSH agent
echo "Checking SSH agent..."

ssh-add -l >/dev/null || {
    echo "Load your SSH key into ssh-agent first."
    exit 1
}


# STEP 5: Ask for the GitLab Runner token
if [ -z "${GITLAB_RUNNER_TOKEN:-}" ]; then
    read -rsp "Enter GitLab Runner token (glrt-...): " GITLAB_RUNNER_TOKEN
    echo
fi

if [[ "$GITLAB_RUNNER_TOKEN" != glrt-* ]]; then
    echo "Invalid Runner token."
    exit 1
fi


# STEP 6: Wait for Ansible Controller
echo "Waiting for Ansible Controller..."

ssh -A -i "$SSH_KEY" \
    -o StrictHostKeyChecking=accept-new \
    "ubuntu@$ANSIBLE_IP" \
    'cloud-init status --wait'


# STEP 7: Download Ansible code on the Controller
echo "Updating Ansible code..."

ssh -A -i "$SSH_KEY" "ubuntu@$ANSIBLE_IP" "
    set -e

    if [ ! -d '$REMOTE_DIR/.git' ]; then
        git clone --branch gitlab-ci '$REPO_URL' '$REMOTE_DIR'
    else
        git -C '$REMOTE_DIR' pull --ff-only origin gitlab-ci
    fi
"


# STEP 8: Copy inventory to the Controller
echo "Uploading Ansible inventory..."

scp -i "$SSH_KEY" \
    "$TEMP_DIR/hosts.ini" \
    "ubuntu@$ANSIBLE_IP:$REMOTE_DIR/ansible/inventory/hosts.ini"


# STEP 9: Run Ansible Playbook
echo "Running Ansible Playbook..."

printf '%s\n' "$GITLAB_RUNNER_TOKEN" | \
ssh -A -i "$SSH_KEY" "ubuntu@$ANSIBLE_IP" '
    set -e

    read -r GITLAB_RUNNER_TOKEN
    export GITLAB_RUNNER_TOKEN

    cd ~/CICD-todoApp/ansible

    ansible-playbook -i inventory/hosts.ini playbooks/site.yml
'

echo "GitLab Runner configured successfully!"

