# The firewall: one security group per machine (web-server, worker-server, data-server).


resource "aws_security_group" "web" {
  name        = "votingapp-web"
  description = "web-server: vote, result, Jump Host"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "vote"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "result"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "SSH nur von meiner IP"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip]
  }

  # Ausgehend alles erlaubt (Terraform entfernt die AWS-Standardregel sonst)
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "votingapp-web-sg"
  }
}

# worker-server: nur SSH vom Jump Host, sonst nichts
resource "aws_security_group" "worker" {
  name        = "votingapp-worker"
  description = "worker-server: keine offenen Ports ausser SSH vom Jump Host"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "SSH vom Jump Host"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.web.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "votingapp-worker-sg"
  }
}

# data-server: Redis und Postgres nur von web und worker, SSH nur vom Jump Host
resource "aws_security_group" "data" {
  name        = "votingapp-data"
  description = "data-server: Redis und PostgreSQL"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "Redis von web und worker"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [aws_security_group.web.id, aws_security_group.worker.id]
  }

  ingress {
    description     = "PostgreSQL von web und worker"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.web.id, aws_security_group.worker.id]
  }

  ingress {
    description     = "SSH vom Jump Host"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.web.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "votingapp-data-sg"
  }
}