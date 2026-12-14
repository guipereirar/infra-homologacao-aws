# Grupo de subnets privadas onde o banco RDS sera criado
resource "aws_db_subnet_group" "postgres" {
  name       = "${var.project_name}-postgres-subnets"
  subnet_ids = aws_subnet.private[*].id

  tags = {
    Name = "${var.project_name}-postgres-subnets"
  }
}

# Firewall do PostgreSQL: aceita porta 5432 apenas do Security Group do cluster EKS
resource "aws_security_group" "rds" {
  name        = "${var.project_name}-rds-sg"
  description = "Libera acesso ao PostgreSQL apenas para os pods do cluster EKS"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "PostgreSQL vindo do EKS"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_eks_cluster.main.vpc_config[0].cluster_security_group_id]
  }

  egress {
    description = "Saida padrao"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-rds-sg"
  }
}

# Banco PostgreSQL gerenciado para homologacao (Single-AZ e privado)
resource "aws_db_instance" "postgres" {
  identifier              = "${var.project_name}-postgres"
  engine                  = "postgres"
  engine_version          = "16"
  instance_class          = var.db_instance_class
  allocated_storage       = 20
  storage_type            = "gp3"
  storage_encrypted       = true
  db_name                 = var.db_name
  username                = var.db_username
  password                = var.db_password
  db_subnet_group_name    = aws_db_subnet_group.postgres.name
  vpc_security_group_ids  = [aws_security_group.rds.id]
  publicly_accessible     = false
  multi_az                = false
  backup_retention_period = 1
  skip_final_snapshot     = true

  tags = {
    Name = "${var.project_name}-postgres"
  }
}
