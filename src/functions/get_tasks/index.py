import json
import ydb
import os
import logging
from datetime import datetime

logger = logging.getLogger()
logger.setLevel(logging.INFO)

def convert_ydb_timestamp(timestamp_value):
    """Конвертирует YDB timestamp в читаемую строку"""
    try:
        # YDB timestamp - микросекунды с эпохи
        if hasattr(timestamp_value, '__len__') and len(timestamp_value) == 8:
            # Это bytes/int64 от YDB
            import struct
            if isinstance(timestamp_value, bytes):
                micros = struct.unpack('>q', timestamp_value)[0]
            else:
                micros = timestamp_value
            
            # Конвертируем в секунды
            seconds = micros / 1_000_000
            dt = datetime.utcfromtimestamp(seconds)
            return dt.isoformat() + 'Z'
        else:
            return str(timestamp_value)
    except Exception as e:
        logger.error(f"Error converting timestamp: {e}")
        return str(timestamp_value)

def handler(event, context):
    try:
        logger.info("Starting get_tasks function")
        
        # Используем значения из вашего вывода
        endpoint = "grpcs://ydb.serverless.yandexcloud.net:2135"
        database = "/ru-central1/b1g71e95h51okii30p25/etnk2e6qsli63u7ovrg2"
        
        # Подключаемся к YDB
        driver = ydb.Driver(
            endpoint=endpoint,
            database=database,
            credentials=ydb.iam.MetadataUrlCredentials(),
        )
        
        driver.wait(timeout=10, fail_fast=True)
        
        # Создаем сессию
        session = driver.table_client.session().create()
        
        # Получаем задачи
        query = """
            SELECT 
                id,
                created_at,
                title,
                video_url,
                status,
                error_message,
                pdf_url
            FROM tasks 
            ORDER BY created_at DESC
            LIMIT 100
        """
        
        result = session.transaction().execute(query, commit_tx=True)
        
        tasks = []
        if result and len(result) > 0 and result[0].rows:
            for row in result[0].rows:
                task = {
                    "id": str(row.id),
                    "created_at": convert_ydb_timestamp(row.created_at),
                    "title": str(row.title),
                    "video_url": str(row.video_url),
                    "status": str(row.status),
                    "error_message": str(row.error_message) if row.error_message else "",
                    "pdf_url": str(row.pdf_url) if row.pdf_url else ""
                }
                tasks.append(logger.info(f"Processed task: {task['id']}"))
        
        driver.stop()
        
        logger.info(f"Returning {len(tasks)} tasks")
        
        return {
            'statusCode': 200,
            'body': json.dumps(tasks, ensure_ascii=False),
            'headers': {
                'Content-Type': 'application/json',
                'Access-Control-Allow-Origin': '*'
            }
        }
        
    except Exception as e:
        logger.error(f"Error in get_tasks: {str(e)}")
        
        # Возвращаем данные даже при ошибке
        return {
            'statusCode': 200,
            'body': json.dumps([], ensure_ascii=False),
            'headers': {
                'Content-Type': 'application/json',
                'Access-Control-Allow-Origin': '*'
            }
        }
