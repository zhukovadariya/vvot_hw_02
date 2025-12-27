terraform {
  required_providers {
    yandex = {
      source = "yandex-cloud/yandex"
    }
  }

  required_version = ">= 0.13"
}

provider "yandex" {
  zone      = "ru-central1-a"
  cloud_id  = var.cloud_id
  folder_id = var.folder_id
}

# Создаем случайный суффикс для уникальности имен
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

# 1. Создаем сервисный аккаунт
resource "yandex_iam_service_account" "sa" {
  name = "${var.prefix}-sa"
  description = "Service account for lecture summary generator"
}

# 2. Назначаем основные роли
resource "yandex_resourcemanager_folder_iam_member" "editor" {
  folder_id = var.folder_id
  role      = "editor"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "ydb_editor" {
  folder_id = var.folder_id
  role      = "ydb.editor"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "storage_editor" {
  folder_id = var.folder_id
  role      = "storage.editor"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "ai_languageModels_user" {
  folder_id = var.folder_id
  role      = "ai.languageModels.user"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "ai_speechkit-stt_user" {
  folder_id = var.folder_id
  role      = "ai.speechkit-stt.user"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "ymq_admin" {
  folder_id = var.folder_id
  role      = "ymq.admin"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

# Роль для отправки сообщений в очередь (нужна функции create_task)
resource "yandex_resourcemanager_folder_iam_member" "ymq_writer" {
  folder_id = var.folder_id
  role      = "ymq.writer"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

# Роль для чтения сообщений из очереди (нужна триггеру)
resource "yandex_resourcemanager_folder_iam_member" "ymq_reader" {
  folder_id = var.folder_id
  role      = "ymq.reader"
  member    = "serviceAccount:${yandex_iam_service_account.sa.id}"
}

# 3. Создаем статический ключ
resource "yandex_iam_service_account_static_access_key" "sa_static_key" {
  service_account_id = yandex_iam_service_account.sa.id
  description        = "Static access key for S3 and SQS"
}

# 4. Создаем базу данных YDB (серверless)
resource "yandex_ydb_database_serverless" "db" {
  name      = "${var.prefix}-db"
  folder_id = var.folder_id
}

# 5. Создаем таблицу tasks
resource "yandex_ydb_table" "tasks_table" {
  path              = "tasks"
  connection_string = yandex_ydb_database_serverless.db.ydb_full_endpoint

  column {
    name     = "id"
    type     = "Utf8"
    not_null = true
  }

  column {
    name     = "created_at"
    type     = "Timestamp"
    not_null = true
  }

  column {
    name     = "title"
    type     = "Utf8"
    not_null = true
  }

  column {
    name     = "video_url"
    type     = "Utf8"
    not_null = true
  }

  column {
    name     = "status"
    type     = "Utf8"
    not_null = true
  }

  column {
    name     = "error_message"
    type     = "Utf8"
    not_null = false
  }

  column {
    name     = "pdf_url"
    type     = "Utf8"
    not_null = false
  }

  primary_key = ["id"]
}

# 6. Создаем Object Storage бакет
resource "yandex_storage_bucket" "bucket" {
  bucket   = "${var.prefix}-bucket-${random_id.bucket_suffix.hex}"
  max_size = 53687091200 # 50GB
  folder_id = var.folder_id

  # Автоматически удаляем временные файлы через 1 час
  lifecycle_rule {
    id      = "temp-files"
    enabled = true

    expiration {
      days = 1
    }

    filter {
      prefix = "temp/"
    }
  }

  # Сохраняем PDF на 2 дня
  lifecycle_rule {
    id      = "pdf-files"
    enabled = true

    expiration {
      days = 2
    }

    filter {
      prefix = "pdf/"
    }
  }
}

# 7. Загружаем frontend файлы в bucket
resource "yandex_storage_object" "main_page" {
  bucket       = yandex_storage_bucket.bucket.bucket
  key          = "index.html"
  source       = "../src/frontend/index.html"
  content_type = "text/html"
  acl          = "public-read"
}

resource "yandex_storage_object" "tasks_page" {
  bucket       = yandex_storage_bucket.bucket.bucket
  key          = "tasks.html"
  source       = "../src/frontend/tasks.html"
  content_type = "text/html"
  acl          = "public-read"
}

# 8. Создаем очередь сообщений (упрощенная - всего одна очередь)
resource "yandex_message_queue" "task_queue" {
  name                       = "${var.prefix}-queue"
  fifo_queue                 = false
  message_retention_seconds  = 1209600 # 14 дней
  visibility_timeout_seconds = 300     # 5 минут

  access_key = yandex_iam_service_account_static_access_key.sa_static_key.access_key
  secret_key = yandex_iam_service_account_static_access_key.sa_static_key.secret_key
}

# 9. Cloud Function: Создание задания
resource "yandex_function" "create_task" {
  name               = "${var.prefix}-create-task"
  description        = "Create new task"
  user_hash          = "v2.0"
  runtime            = "python39"
  entrypoint         = "index.handler"
  memory             = 128
  execution_timeout  = 30
  service_account_id = yandex_iam_service_account.sa.id
  folder_id          = var.folder_id

  content {
    zip_filename = "${path.module}/../src/functions/create_task.zip"
    }

  environment = {
    YDB_ENDPOINT    = "grpcs://ydb.serverless.yandexcloud.net:2135"
    YDB_DATABASE    = yandex_ydb_database_serverless.db.database_path
    QUEUE_URL       = "https://message-queue.api.cloud.yandex.net/b1g${var.folder_id}/${var.prefix}-queue"
    BUCKET_NAME     = yandex_storage_bucket.bucket.bucket
    AWS_ACCESS_KEY_ID = yandex_iam_service_account_static_access_key.sa_static_key.access_key
    AWS_SECRET_ACCESS_KEY = yandex_iam_service_account_static_access_key.sa_static_key.secret_key
  }
}

# 10. Cloud Function: Получение списка заданий
resource "yandex_function" "get_tasks" {
  name               = "${var.prefix}-get-tasks"
  description        = "Get all tasks"
  user_hash          = "v2.0"
  runtime            = "python39"
  entrypoint         = "index.handler"
  memory             = 128
  execution_timeout  = 30
  service_account_id = yandex_iam_service_account.sa.id
  folder_id          = var.folder_id

  content {
    zip_filename = "${path.module}/../src/functions/get_tasks.zip"
    }

  environment = {
    YDB_ENDPOINT = "grpcs://ydb.serverless.yandexcloud.net:2135"
    YDB_DATABASE = yandex_ydb_database_serverless.db.database_path
  }
}

# 11. Cloud Function: Обработка задания (основная логика)
resource "yandex_function" "process_task" {
  name               = "${var.prefix}-process-task"
  description        = "Process task - download video, convert audio, recognize speech, generate summary"
  user_hash          = "v1.4"
  runtime            = "python39"
  entrypoint         = "index.handler"
  memory             = 512
  execution_timeout  = 600
  service_account_id = yandex_iam_service_account.sa.id
  folder_id          = var.folder_id

    content {
       zip_filename = "${path.module}/../src/functions/process_task.zip"
    }
  environment = {
    YDB_ENDPOINT    = yandex_ydb_database_serverless.db.ydb_api_endpoint
    YDB_DATABASE    = yandex_ydb_database_serverless.db.database_path
    BUCKET_NAME     = yandex_storage_bucket.bucket.bucket
    FOLDER_ID       = var.folder_id
    AWS_ACCESS_KEY_ID = yandex_iam_service_account_static_access_key.sa_static_key.access_key
    AWS_SECRET_ACCESS_KEY = yandex_iam_service_account_static_access_key.sa_static_key.secret_key
  }
}

# 12. Триггер для обработки очереди
resource "yandex_function_trigger" "queue_trigger" {
  name      = "${var.prefix}-queue-trigger"
  folder_id = var.folder_id

  message_queue {
    batch_cutoff       = 10
    queue_id           = yandex_message_queue.task_queue.arn
    service_account_id = yandex_iam_service_account.sa.id
    batch_size         = 1
  }

  function {
    id                 = yandex_function.process_task.id
    service_account_id = yandex_iam_service_account.sa.id
  }
}

# 13. API Gateway для фронтенда
resource "yandex_api_gateway" "api_gw" {
  name      = "${var.prefix}-api-gw"
  folder_id = var.folder_id

  spec = <<-EOT
openapi: 3.0.0
info:
  title: Lecture Summary API
  version: 1.0.0
paths:
  /:
    get:
      x-yc-apigateway-integration:
        type: object_storage
        bucket: ${yandex_storage_bucket.bucket.bucket}
        object: index.html
        service_account_id: ${yandex_iam_service_account.sa.id}
      responses:
        '200':
          description: OK
        '404':
          description: Not Found
  
  /tasks:
    get:
      x-yc-apigateway-integration:
        type: object_storage
        bucket: ${yandex_storage_bucket.bucket.bucket}
        object: tasks.html
        service_account_id: ${yandex_iam_service_account.sa.id}
      responses:
        '200':
          description: OK
  
  /api/tasks:
    post:
      x-yc-apigateway-integration:
        type: cloud_functions
        function_id: ${yandex_function.create_task.id}
        service_account_id: ${yandex_iam_service_account.sa.id}
      responses:
        '200':
          description: Success
        '400':
          description: Bad Request
        '500':
          description: Internal Server Error
    
    get:
      x-yc-apigateway-integration:
        type: cloud_functions
        function_id: ${yandex_function.get_tasks.id}
        service_account_id: ${yandex_iam_service_account.sa.id}
      responses:
        '200':
          description: Success
        '500':
          description: Internal Server Error
  
  /pdf/{id}:
    get:
      parameters:
        - name: id
          in: path
          required: true
          schema:
            type: string
      x-yc-apigateway-integration:
        type: object_storage
        bucket: ${yandex_storage_bucket.bucket.bucket}
        object: pdf/{id}.pdf
        service_account_id: ${yandex_iam_service_account.sa.id}
      responses:
        '200':
          description: OK
        '404':
          description: Not Found
EOT
}

# 14. Outputs (вывод информации после развертывания)
output "api_gateway_url" {
  value = yandex_api_gateway.api_gw.domain
  description = "URL for accessing the application"
}

output "bucket_name" {
  value = yandex_storage_bucket.bucket.bucket
  description = "Name of the created bucket"
}

output "ydb_endpoint" {
  value = yandex_ydb_database_serverless.db.ydb_full_endpoint
  description = "YDB endpoint"
}