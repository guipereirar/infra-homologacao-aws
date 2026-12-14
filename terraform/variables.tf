variable "aws_region" {
  description = "Regiao AWS onde o ambiente de homologacao sera criado."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefixo usado para nomear os recursos do projeto."
  type        = string
  default     = "app-homologacao"
}

variable "vpc_cidr" {
  description = "Bloco CIDR principal da VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "eks_version" {
  description = "Versao do Kubernetes no cluster Amazon EKS."
  type        = string
  default     = "1.31"
}

variable "eks_node_instance_type" {
  description = "Tipo de instancia EC2 usada nos worker nodes do EKS."
  type        = string
  default     = "t3.medium"
}

variable "db_name" {
  description = "Nome do banco de dados inicial criado no PostgreSQL."
  type        = string
  default     = "appdb"
}

variable "db_username" {
  description = "Usuario administrador do banco PostgreSQL."
  type        = string
  default     = "appuser"
}

variable "db_password" {
  description = "Senha do banco PostgreSQL (definir no terraform.tfvars ou TF_VAR_db_password)."
  type        = string
  sensitive   = true
}

variable "db_instance_class" {
  description = "Classe da instancia RDS PostgreSQL para homologacao."
  type        = string
  default     = "db.t4g.micro"
}
