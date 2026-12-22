# The three servers. Tag Name them web-server, worker-server and data-server so the whole class talks about the same machines.


# Aktuelles Ubuntu 24.04 von Canonical
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]   # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_instance" "web" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.small"   # zwei Apps auf einer Maschine, t3.micro kann swappen
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.web.id]
  key_name               = aws_key_pair.main.key_name

  metadata_options {
    http_tokens   = "required"   # IMDSv2 erzwingen
    http_endpoint = "enabled"
  }

  tags = {
    Name = "web-server"
  }
}
resource "aws_instance" "worker" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.medium"   # .NET-Build braucht viel RAM
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.worker.id]
  key_name               = aws_key_pair.main.key_name

  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  tags = {
    Name = "worker-server"
  }
}

resource "aws_instance" "data" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = "t3.small"    # Redis + Postgres: Speicher zuerst
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.data.id]
  key_name               = aws_key_pair.main.key_name

#install postgres and redis
  user_data                   = file("${path.module}/userdata/data.sh")
  user_data_replace_on_change = true

  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  tags = {
    Name = "data-server"
  }
}
