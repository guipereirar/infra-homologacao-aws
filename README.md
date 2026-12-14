# Ambiente de Homologacao na AWS (EKS + RDS + Observabilidade)

Repositorio criado para preparar um ambiente de homologacao na AWS usando **Terraform**, **Kubernetes (Amazon EKS)**, **PostgreSQL gerenciado (Amazon RDS)**, monitoramento com **Prometheus + Grafana** e validacao automatica no **GitHub Actions**.

---

## Desenho da Solucao

A ideia foi separar a camada de entrada publica da camada onde rodam a aplicacao e o banco de dados:

1. **Rede (`terraform/network.tf`):** uma VPC (`10.0.0.0/16`) distribuida em 2 zonas de disponibilidade (AZs).
   - **2 subnets publicas:** recebem o Internet Gateway, o Load Balancer do servico Tomcat e 1 NAT Gateway (optei por 1 NAT Gateway unico para conter custos em homologacao; em producao o ideal e 1 por AZ).
   - **2 subnets privadas:** recebem os worker nodes do cluster EKS e a instancia do PostgreSQL no RDS, sem acesso direto pela internet.
2. **Kubernetes (`terraform/eks.tf` + `k8s/`):** cluster Amazon EKS com node group de 2 instancias `t3.medium` (escalando entre 1 e 3) rodando os pods do Tomcat no namespace `homologacao` (2 replicas iniciais com HPA ate 4).
3. **Banco de dados (`terraform/rds.tf`):** Amazon RDS PostgreSQL 16 (`db.t4g.micro`, Single-AZ para homologacao) com disco criptografado e Security Group liberando a porta `5432` exclusivamente para o Security Group do cluster EKS.
4. **Observabilidade (`monitoring/`):** instalacao do `kube-prometheus-stack` via Helm no namespace `monitoring` (Prometheus + Alertmanager + Grafana), junto de um `ServiceMonitor` pronto para coletar metricas da API Java quando o endpoint Prometheus estiver exposto, e acesso ao Grafana via `kubectl port-forward` (sem expor painel administrativo em IP publico).
5. **Integracao com GitHub (`.github/workflows/ci.yml`):** a cada push ou pull request na branch `main`, o GitHub Actions valida formatacao e sintaxe do Terraform (`fmt` e `validate`) e verifica a sintaxe dos manifests YAML de Kubernetes.

```mermaid
flowchart LR
  User["Usuario / QA"] -->|"HTTP :80"| LB["AWS Load Balancer (Subnets Publicas)"]

  subgraph VPC["VPC 10.0.0.0/16 (2 AZs)"]
    subgraph Pub["Subnets Publicas"]
      LB
      NAT["1 NAT Gateway (saida internet)"]
    end

    subgraph Priv["Subnets Privadas"]
      subgraph EKS["Amazon EKS (2x t3.medium)"]
        App["Deployment: tomcat-api (2 replicas, :8080)"]
        Mon["kube-prometheus-stack (Prometheus + Grafana)"]
        Mon -->|"ServiceMonitor / port-forward"| App
      end

      RDS[("Amazon RDS PostgreSQL 16 (:5432, criptografado)")]
      App -->|"SG EKS -> RDS :5432"| RDS
    end

    LB --> App
    Priv --> NAT
  end
```

---

## Estrutura do Repositorio

| Caminho | O que contem |
| --- | --- |
| `terraform/versions.tf` | Versoes do Terraform/AWS Provider e tags padrao |
| `terraform/variables.tf` | Variaveis configuraveis (regiao, tipo de EC2, banco) |
| `terraform/terraform.tfvars.example` | Modelo de variaveis locais (nunca subir `terraform.tfvars`) |
| `terraform/network.tf` | VPC, subnets publicas e privadas em 2 AZs, IGW, NAT Gateway e rotas |
| `terraform/eks.tf` | IAM Roles, cluster Amazon EKS e node group em subnets privadas |
| `terraform/rds.tf` | Subnet group, Security Group restrito e instancia RDS PostgreSQL |
| `terraform/outputs.tf` | Saidas uteis (endpoint do cluster, endereco do RDS e comando do `kubectl`) |
| `k8s/` | `Namespace`, `ConfigMap`, `Secret` de exemplo, `Deployment` Tomcat, `Service` e `HPA` |
| `monitoring/` | Values enxutos para `kube-prometheus-stack` e `ServiceMonitor` do Tomcat |
| `.github/workflows/ci.yml` | Esteira de validacao de Terraform e manifests YAML |

---

## Como Aplicar Passo a Passo

### Pre-requisitos na maquina
- Terraform `>= 1.6`
- AWS CLI v2 autenticado (`aws configure`) em uma conta de teste
- `kubectl` e `helm` instalados

### 1. Subir a infraestrutura base na AWS (Terraform)
```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```
Edite `terraform/terraform.tfvars` e defina uma senha forte em `db_password` (tambem e possivel passar via `export TF_VAR_db_password="sua-senha"`). Depois execute:

```bash
terraform init
terraform plan
terraform apply
```
*(A criacao do EKS e do RDS costuma levar de 12 a 18 minutos.)*

Ao final, anote os valores exibidos em **`rds_address`** e **`configure_kubectl`**.

### 2. Conectar o `kubectl` e subir o Tomcat no EKS
Configure o contexto local usando o comando exibido no output do Terraform:
```bash
aws eks update-kubeconfig --region us-east-1 --name app-homologacao-eks
```

Crie o namespace e o Secret com as mesmas credenciais informadas no banco RDS (sem salvar senha no Git):
```bash
kubectl apply -f k8s/namespace.yaml

kubectl create secret generic postgres-credentials \
  --namespace homologacao \
  --from-literal=DB_USER=appuser \
  --from-literal=DB_PASSWORD='SUA_SENHA_AQUI'
```
*(Opcional: para usar arquivo local, copie `k8s/secret.example.yaml` para `k8s/secret.yaml`, que ja esta no `.gitignore`, preencha a senha e aplique com `kubectl apply -f k8s/secret.yaml`.)*

No arquivo `k8s/configmap.yaml`, substitua `SUBSTITUIR_PELO_RDS_ADDRESS` pelo endereco real exibido no output `rds_address` do Terraform e aplique os manifests:
```bash
kubectl apply -f k8s/configmap.yaml
kubectl apply -f k8s/deployment.yaml
kubectl apply -f k8s/service.yaml
kubectl apply -f k8s/hpa.yaml
```

Acompanhe os pods e aguarde o endereco do Load Balancer:
```bash
kubectl get pods,svc -n homologacao
```

### 3. Subir Prometheus e Grafana (Observabilidade)
Instale a stack oficial via Helm no namespace `monitoring` usando o arquivo de configuracao enxuto deste repositorio:
```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

helm upgrade --install kube-prometheus prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  -f monitoring/values-kube-prometheus-stack.yaml
```

Aplique o `ServiceMonitor` para o Prometheus monitorar o servico do Tomcat:
```bash
kubectl apply -f monitoring/servicemonitor-tomcat.yaml
```

Para abrir o Grafana localmente sem expor uma URL publica:
```bash
# Descobrir a senha inicial do usuario admin do Grafana
kubectl get secret -n monitoring kube-prometheus-grafana -o jsonpath="{.data.admin-password}" | base64 -d; echo

# Abrir tunel local para o Grafana em http://localhost:3000
kubectl port-forward -n monitoring svc/kube-prometheus-grafana 3000:80
```

### 4. Como limpar tudo ao encerrar os testes
Para nao deixar Load Balancers orfaos travando a remocao da VPC, apague primeiro os recursos do Kubernetes e depois destrua a infra com o Terraform:
```bash
kubectl delete -f k8s/
helm uninstall kube-prometheus -n monitoring
cd terraform && terraform destroy
```

---

## O que ficou de fora (escopo de 4 horas / proximos passos)

Como o prazo sugerido foi de 4 horas e nao havia deploy ao vivo em conta propria, deixei documentado o que nao entrou nesta versao e seria o proximo passo para endurecer esse ambiente:

1. **Remote State do Terraform (S3 + trava):** hoje o state fica local por praticidade para quem for clonar e testar rapido. Em time, configuraria `backend "s3"` com versionamento e `use_lockfile = true`.
2. **Ingress com HTTPS/TLS:** o servico do Tomcat usa `Service type: LoadBalancer` direto na porta 80 por simplicidade. O passo seguinte seria instalar o AWS Load Balancer Controller, criar certificado no ACM e configurar um `Ingress` com HTTPS.
3. **Gestao automatica de segredos e DNS dinamico:** hoje o operador preenche `rds_address` no `ConfigMap` e cria a `Secret` manualmente antes do `kubectl apply`. Em ambiente real, usaria External Secrets Operator lendo do AWS Secrets Manager e preenchimento automatico no deploy.
4. **Probes HTTP e metricas da API Java real:** na imagem base do Tomcat sem `.war` compilado, a rota `/` devolve HTTP 404. Por isso deixei as probes usando `tcpSocket` na porta 8080 para garantir que o container suba sem reiniciar em loop; ao colocar o `.war` da API Java, basta ajustar a probe para `httpGet` (`/actuator/health` ou `/health`) e expor o endpoint `/actuator/prometheus` (ou JMX Exporter) para o `ServiceMonitor`.
5. **Esteira de CD completa:** o GitHub Actions atual valida sintaxe e formatacao (`CI`). Faltou adicionar um workflow de build da imagem Docker com o `.war`, push no ECR e deploy no EKS via autenticacao OIDC.
6. **Alta disponibilidade completa (producao):** em homologacao usei 1 NAT Gateway e RDS Single-AZ para economizar; em producao mudaria para 1 NAT Gateway por AZ e `multi_az = true` no RDS.

---

## Uso de IA neste desafio

Estou comecando agora em **AWS** e **Terraform** (venho com base maior em Linux, Docker, Python e nocoes iniciais de Kubernetes e observabilidade), entao usei IA de forma ativa neste desafio para montar o desenho inicial e escrever os arquivos de Terraform, Kubernetes, Helm e CI.

Em vez de gerar tudo sem criterio, dividi os pedidos por camadas (rede, EKS, RDS, manifests do Tomcat e observabilidade), pedi arquivos `.tf` planos em vez de varios modulos aninhados para conseguir acompanhar melhor, e **pedi explicitamente para a IA revisar o repositorio inteiro e propor melhorias** de seguranca, custo e funcionamento, alem de me explicar os recursos criados.

As principais melhorias que sairam dessa revisao foram:

1. **Adequacao de custo para homologacao:** usar 1 NAT Gateway unico e RDS Single-AZ (`db.t4g.micro`), mantendo 2 subnets publicas e 2 privadas e deixando documentado no README o que mudaria para producao.
2. **Probes do Tomcat sem `.war`:** na revisao foi apontado que `httpGet` em `/` retornaria HTTP 404 na imagem padrao do Tomcat sem aplicacao empacotada, fazendo o pod falhar no healthcheck. Ajustei para `tcpSocket` na porta `8080`, com comentario no `deployment.yaml` indicando onde trocar para `/actuator/health` quando o `.war` existir.
3. **Credenciais fora do Git:** evitar senhas fixas em codigo, usando `terraform.tfvars` (no `.gitignore`) e `k8s/secret.example.yaml` com instrucao via `kubectl create secret generic`.
4. **Validacao local e no CI:** rodar `terraform fmt -check`, `terraform validate` e checagem de sintaxe YAML via Python (PyYAML) localmente e automatizar essas mesmas validacoes no GitHub Actions.

Varios detalhes mais especificos de AWS, Terraform e Helm que entraram nessa revisao ainda estao em fase de estudo e consolidacao pratica para mim. Pelo limite sugerido de 4 horas e para nao entregar configuracoes que nao consegui testar ao vivo, itens mais complexos como Ingress com HTTPS/ACM, remote state no S3, External Secrets e pipeline completo de CD com push para o ECR ficaram documentados aqui no README como proximos passos.
