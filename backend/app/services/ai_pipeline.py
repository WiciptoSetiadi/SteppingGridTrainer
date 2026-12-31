import logging
from typing import Optional, Dict, Any
from app.core.config import settings
from app.repositories.supabase_repo import SupabaseRepository
from app.services.feature_extractor import FeatureExtractor
from app.services.prediction_engine import PredictionEngine
from app.services.recommendation_engine import RecommendationEngine
from app.models.schemas import FullAnalysisResult, SessionFeatures, PredictionResult, RecommendationResult

logger = logging.getLogger(__name__)


class AIPipeline:
    """
    Orkestrator pemrosesan sistem cerdas Stepping Grid Trainer (SDD Gambar 2. Arsitektur AI & Gambar 24).
    Mengkombinasikan ekstraksi fitur, estimasi target regresi, dan rekomendasi adaptif.
    """

    def __init__(self, repo: Optional[SupabaseRepository] = None):
        self.repo = repo or SupabaseRepository()

    @staticmethod
    def _features_from_row(row: Dict[str, Any], layout_code: Optional[str]) -> SessionFeatures:
        return SessionFeatures(
            session_id=row["session_id"],
            total_steps=int(row.get("total_steps", 0)),
            correct_steps=int(row.get("correct_steps", 0)),
            incorrect_steps=int(row.get("incorrect_steps", 0)),
            accuracy_percent=float(row.get("accuracy_percent", 0.0)),
            total_duration_ms=int(row.get("total_duration_ms", 0)),
            average_reaction_ms=float(row.get("average_reaction_ms", 0.0)),
            left_right_ratio=float(row["left_right_ratio"]) if row.get("left_right_ratio") is not None else None,
            layout_code=layout_code
        )

    @staticmethod
    def _prediction_from_row(row: Dict[str, Any]) -> PredictionResult:
        return PredictionResult(
            session_id=row["session_id"],
            model_version=row.get("model_version", "linreg-v1"),
            predicted_value=float(row["predicted_value"]) if row.get("predicted_value") is not None else None,
            prediction_unit=row.get("prediction_unit", "sessions"),
            confidence_score=float(row.get("confidence_score", 0.0)),
            notes=row.get("notes")
        )

    @staticmethod
    def _recommendation_from_row(row: Dict[str, Any]) -> RecommendationResult:
        return RecommendationResult(
            session_id=row["session_id"],
            recommended_mode=row.get("recommended_mode", "Sekuensial"),
            recommended_tempo_ms=int(row.get("recommended_tempo_ms", 1500)),
            recommendation_text=row.get("recommendation_text", "")
        )

    async def run(self, session_id: int, force: bool = False) -> FullAnalysisResult:
        logger.info("Memulai pipeline AI untuk session_id=%s (force=%s)", session_id, force)

        # 1. Ambil data sesi dari Supabase (sekalian validasi keberadaan dan status)
        session_data = await self.repo.get_session(session_id)
        if not session_data:
            raise ValueError(f"Sesi dengan ID {session_id} tidak ditemukan di database.")

        session_status = session_data.get("session_status")
        if session_status != "completed":
            raise ValueError(
                f"Sesi dengan ID {session_id} berstatus '{session_status}', belum 'completed'."
            )

        user_id = session_data.get("user_id")
        config = session_data.get("session_config") or {}
        layout_info = config.get("layout") or {}
        layout_code = layout_info.get("layout_code", "SQUARE_2X2")
        layout_id = config.get("layout_id")
        current_tempo = config.get("target_tempo_ms", 1500)
        training_mode_info = session_data.get("training_mode") or {}
        current_mode = training_mode_info.get("mode_name") or "Sekuensial"

        # 2. Cek idempotensi jika tidak dipaksa re-analisis (tangani partial failure dengan aman)
        existing_result_row = None
        existing_prediction_row = None
        existing_recommendation_row = None
        if not force:
            existing_result_row = await self.repo.get_session_result(session_id)
            if existing_result_row:
                existing_prediction_row = await self.repo.get_latest_ai_prediction(session_id)
                existing_recommendation_row = await self.repo.get_latest_ai_recommendation(session_id)
                if existing_prediction_row and existing_recommendation_row:
                    logger.info("Session %s sudah diproses lengkap sebelumnya (idempotent).", session_id)
                    return FullAnalysisResult(
                        session_id=session_id,
                        features=self._features_from_row(existing_result_row, layout_code),
                        prediction=self._prediction_from_row(existing_prediction_row),
                        recommendation=self._recommendation_from_row(existing_recommendation_row),
                    )
                logger.warning(
                    "Session %s memiliki session_result parsial (prediction=%s, recommendation=%s); melengkapi langkah yang hilang.",
                    session_id,
                    bool(existing_prediction_row),
                    bool(existing_recommendation_row),
                )

        # 3. Ekstraksi Fitur (M-08) jika force atau belum ada session_result
        if force or not existing_result_row:
            steps = await self.repo.get_session_steps(session_id)
            started_at = session_data.get("started_at")
            ended_at = session_data.get("ended_at")

            features: SessionFeatures = FeatureExtractor.extract(
                session_id=session_id,
                steps=steps,
                started_at=started_at,
                ended_at=ended_at,
                layout_code=layout_code
            )
            await self.repo.upsert_session_result(features)
        else:
            features = self._features_from_row(existing_result_row, layout_code)

        # 4. Ambil riwayat sesi pasien untuk layout ini
        history_results = await self.repo.get_user_session_history(user_id=user_id, layout_id=layout_id)

        # 5. Prediksi Estimasi Capai Target (M-09)
        if force or not existing_prediction_row:
            prediction: PredictionResult = PredictionEngine.predict(
                session_id=session_id,
                history_results=history_results,
                target_accuracy=settings.TARGET_ACCURACY,
                model_version="linreg-v1"
            )
            await self.repo.insert_ai_prediction(prediction)
        else:
            prediction = self._prediction_from_row(existing_prediction_row)

        # 6. Rekomendasi Adaptif (M-10)
        if force or not existing_recommendation_row:
            recommendation: RecommendationResult = RecommendationEngine.recommend(
                session_id=session_id,
                features=features,
                current_mode=current_mode,
                current_tempo_ms=current_tempo,
                history_results=history_results
            )
            await self.repo.insert_ai_recommendation(recommendation)
        else:
            recommendation = self._recommendation_from_row(existing_recommendation_row)

        logger.info(
            "Pipeline AI selesai untuk session_id=%s: acc=%s%%, pred=%s (%s), mode=%s, tempo=%s ms",
            session_id,
            features.accuracy_percent,
            prediction.predicted_value,
            prediction.prediction_unit,
            recommendation.recommended_mode,
            recommendation.recommended_tempo_ms,
        )

        return FullAnalysisResult(
            session_id=session_id,
            features=features,
            prediction=prediction,
            recommendation=recommendation
        )
