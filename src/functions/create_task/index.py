import json
import uuid
import os
import ydb
from datetime import datetime
import logging

logger = logging.getLogger()
logger.setLevel(logging.INFO)  # Уменьшим логирование

def handler(event, context):
    try:
        # Получаем тело запроса
        body = json.loads(event['body'])
        title = body.get('title', '').strip()
        video_url = body.get('video_url', '').strip()
        
        logger.info(f"Creating task: '{title}'")
        
        # Валидация
        if not title or not video_url:
            return {
                "statusCode": 400,
                "body": json.dumps({"error": "Заполните все поля"}),
                "headers": {"Content-Type": "application/json", "Access-Control-Allow-Origin": "*"}
            }
        
        # Генерируем ID
        task_id = str(uuid.uuid4())
        
        # Параметры YDB
        ydb_endpoint = os.getenv('YDB_ENDPOINT', 'grpcs://ydb.serverless.yandexcloud.net:2135')
        ydb_database = os.getenv('YDB_DATABASE', '/ru-central1/b1g71e95h51okii30p25/etnk2e6qsli63u7ovrg2')
        
        # Подключаемся к YDB
        driver = ydb.Driver(
            endpoint=ydb_endpoint,
            database=ydb_database,
            credentials=ydb.iam.MetadataUrlCredentials(),
        )
        
        driver.wait(timeout=10)
        
        # Создаем сессию
        session = driver.table_client.session().create()
        
        # ПРАВИЛЬНЫЙ запрос с параметрами
        query = """
            DECLARE $id AS Utf8;
            DECLARE $created_at AS Timestamp;
            DECLARE $title AS Utf8;
            DECLARE $video_url AS Utf8;
            DECLARE $status AS Utf8;
            DECLARE $error_message AS Utf8;
            DECLARE $pdf_url AS Utf8;
            
            INSERT INTO tasks (id, created_at, title, video_url, status, error_message, pdf_url)
            VALUES ($id, $created_at, $title, $video_url, $status, $error_message, $pdf_url)
        """
        
        # Подготавливаем и выполняем
        prepared_query = session.prepare(query)
        
        session.transaction().execute(
            prepared_query,
            {
                '$id': task_id,
                '$created_at': datetime.now(),
                '$title': title,
                '$video_url': video_url,
                '$status': 'queued',
                '$error_message': '',
                '$pdf_url': ''
            },
            commit_tx=True
        )
        
        driver.stop()
        logger.info(f"✅ Task saved to YDB: {task_id}")
        
        # Успешный ответ
        return {
            "statusCode": 200,
            "body": json.dumps({
                "id": task_id,
                "title": title,
                "video_url": video_url,
                "status": "queued",
                "message": "Задание успешно создано"
            }, ensure_ascii=False),
            "headers": {
                "Content-Type": "application/json",
                "Access-Control-Allow-Origin": "*"
            }
        }
        
    except ydb.Error as e:
        logger.error(f"YDB error: {e}")
        return {
            "statusCode": 500,
            "body": json.dumps({"error": f"Ошибка базы данных: {str(e)}"}),
            "headers": {"Content-Type": "application/json", "Access-Control-Allow-Origin": "*"}
        }
    except Exception as e:
        logger.error(f"Error: {e}")
        return {
            "statusCode": 500,
            "body": json.dumps({"error": f"Внутренняя ошибка: {str(e)}"}),
            "headers": {"Content-Type": "application/json", "Access-Control-Allow-Origin": "*"}
        }