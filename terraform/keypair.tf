# The SSH key pair for the three servers, created by Terraform. deploy.sh and the checker expect:
#   - the key pair is named votingapp-<your handle> (the whole class shares one AWS account)
#   - the private key is written to votingapp.pem in the root of the repository (never commit it)
#   - all three servers use this one key pair
# Schlüssel erzeugen
resource "tls_private_key" "main" {
  algorithm = "ED25519"
}

# Öffentlichen Teil als Key Pair in AWS registrieren
resource "aws_key_pair" "main" {
  key_name   = "votingapp-daniel"   
  public_key = tls_private_key.main.public_key_openssh
}

# Privaten Teil ins Repo-Root schreiben (ist in .gitignore)
resource "local_sensitive_file" "private_key" {
  content         = tls_private_key.main.private_key_openssh
  filename        = "${path.root}/../votingapp.pem"
  file_permission = "0400"
}