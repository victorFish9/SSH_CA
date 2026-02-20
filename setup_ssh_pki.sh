#!/bin/bash


#1. Configuration & Inputs
echo "--- SHH PKI Setup Script ---"
read -p "Enter Target VM IP Address: " TARGET_IP
read -p "Enter Target VM Username: " TARGET_USER
read -p "Enter a name for this connection (e.g., 'my_vm'):" CONNECTION_NAME


# Directory to store generated keys and configs
PKI_DIR="$HOME/.ssh/pki"
mkdir -p "$PKI_DIR"

# SSH options to bypass host key checking for initial setup
SSH_OPTS="-o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no LogLevel=ERROR"


echo ""
echo "Starting setup for $TARGET_USER@$TARGET_IP..."

# 2. CA Setup
CA_KEY="$PKI_DIR/ca_key"
if [ -f "$CA_KEY" ]; then
    echo "CA key already exists. Skipping CA generation."
else
    echo "Generating CA key..."
    ssh-keygen -t ed 25519 -f "$CA_KEY" -N "" -C "SSH CA" -N "" -q
    echo "CA key generated at $CA_KEY"
fi

# 3. User Identity Setup
USER_KEY="$PKI_DIR/id_${CONNECTION_NAME}"
if [ -f "$USER_KEY" ]; then
    echo "Generating User Key for $CONNECTION_NAME..."
    ssh-keygen -t ed25519 -f "$USER_KEY" -C "User Key for $CONNECTION_NAME" -N "" -q

    echo "Signing User Key..."

    ssh-keygen -s "$CA_KEY" -I "mac_user" -n "$TARGET_USER" -V +30d "$USER_KEY.pub"
    echo "User Key signed."
else
    echo "User key for $CONNECTION_NAME already exists. Skipping user key generation."
fi

# 4. Target Host Setup
echo "Connecting to Target to gather identity (Password may be required)..."
IDENT=$(ssh $SSH_OPTS "$TARGET_USER@$TARGET_IP" "hostname")
PRINC=$(ssh $SSH_OPTS "$TARGET_USER@$TARGET_IP" "(hostname -s; hostname -f; hostname -I) | xargs -n1 | paste -sd,")

echo "   Target identified as: $IDENT"
echo "   Principals: $PRINC"

echo "Generating Host Key for Target..."

echo "Donloading Target Public Key..."
scp $SSH_OPTS "$TARGET_USER@$TARGET_IP:/etc/ssh/ssh_managed_host_key.pub" "${PKI_DIR}/host_${CONNECTION_NAME}_host.pub"

echo "Signing Host Key..."
ssh-keygen -s "$CA_KEY" -h -I "$IDENT" -n "$PRINC" "${PKI_DIR}/${CONNECTION_NAME}_host.pub"

echo "uploading Signed Certificates to Target..."
scp $SSH_OPTS "${PKI_DIR}/${CONNECTION_NAME}_host-cert.pub" "$TARGET_USER@$TARGET_IP:~/"

echo "Configuring SSH Daemon on Target..."
ssh $SSH_OPTS -t "$TARGET_USER@$TARGET_IP" "
    sudo mv ~/ssh_managed_host_key-cert.pub /etc/ssh/ &&
    sudo mv ~/ca_key.pub /etc/ssh/ssh_trusted_user_ca &&
    sudo chown root:root /etc/ssh/ssh_managed_host_key-cert.pub /etc/ssh/ssh_trusted_user_ca &&
    sudo bash -c 'cat > /etc/ssh/sshd_config.d/pki.conf << EOF
HostKey /etc/ssh/ssh_managed_host_key
HostCertificate /etc/ssh/ssh_managed_host_key-cert.pub
TrustedUserCAKeys /etc/ssh/ssh_trusted_user_ca
EOF' &&
    sudo systemctl reload sshd
"
echo "Target Configured."

# 5. Local SSH Client Configuration
echo "Configuring local SSH client..."

KNOWN_HOSTS_ENTRY="@cert-authority * $(cat ${CA_KEY}.pub)"
if ! grep -q "$KNOWN_HOSTS_ENTRY" ~/.ssh/known_hosts; then
    echo "$KNOWN_HOSTS_ENTRY" >> ~/.ssh/known_hosts
    echo "Added CA to known_hosts."
fi

CONFIG_BLOCK="
Host $CONNECTION_NAME
    HostName $TARGET_IP
    User $TARGET_USER
    IdentityFile $USER_KEY
    CertificateFile ${USER_KEY}-cert.pub
"

if ! grep -q "Host $CONNECTION_NAME" ~/.ssh/config; then
    echo "$CONFIG_BLOCK" >> ~/.ssh/config
    echo "   Added host block to ~/.ssh/config."
else
    echo "   Host block already exists in config."
fi

echo ""
echo "Setup Complete!"
echo "Try connecting now with: ssh -v $CONNECTION_NAME"