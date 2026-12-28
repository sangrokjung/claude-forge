---
name: agent-router
description: "전문 에이전트 자동 라우팅. 배포된 16개 에이전트의 구현 계획, 아키텍처, TDD, 빌드 복구, 디버깅, 코드·보안·DB 리뷰, E2E, 검증·재검증, 코드 정리, 문서 갱신 안내"
---

<SUBAGENT-STOP>
서브에이전트로 실행 중이면 이 스킬을 건너뛴다. 재귀 스폰 방지.
</SUBAGENT-STOP>

# Agent Router

> 비유: 병원 접수 데스크. 환자가 "배가 아파요"라고 하면 내과로, "뼈가 부러졌어요"라면 정형외과로 배정한다. 접수 데스크가 직접 진료하지 않는다.

## 규칙 (CRITICAL)

1. 아래 라우팅 테이블에서 매칭되는 에이전트가 있으면 → **반드시 Agent tool로 스폰**
2. 매칭이 없으면 → 이 스킬을 무시하고 직접 처리
3. 사용자가 "직접 해" 또는 "에이전트 없이"라고 하면 → 라우팅 스킵
4. 여러 에이전트가 매칭되면 → 가장 구체적인 것 선택
5. 에이전트 스폰 시 사용자의 원본 요청을 그대로 전달 (요약/변형 금지)

## 라우팅 테이블

agents/*.md의 name·description 기준이다. 요청의 키워드와 작업 상황을 함께 보고 선택한다.

| 요청·상황 | 에이전트 |
|-----------|---------|
| 복잡한 기능·아키텍처 변경·멀티스텝 리팩토링의 구현 전 계획, spec·인수 기준 작성 (구현하지 않음) | planner |
| 아키텍처 분석, C4·ADR·Fitness Functions, 기술 부채·순환 의존성 분석, 모듈 경계·마이크로서비스 설계 | architect |
| 새 기능·버그 수정·리팩토링 시작 시 테스트 먼저 작성하고 Red-Green-Refactor로 구현 | tdd-guide |
| 빌드 실패·타입·컴파일·import 오류·의존성 이슈를 최소 변경으로 복구 | build-error-resolver |
| 재현되지만 원인이 불명확한 런타임 버그를 재현 → bisect → 가설 → 검증으로 조사 | systematic-debugger |
| bisect로 결론이 안 나거나 CI와 로컬 불일치·간헐적 실패·여러 계층/시스템에 걸친 회귀의 근본 원인 분석, 5-why·어골도·수정안 작성 | rca-debugger |
| 앞 단계의 제한된 수정이 실패하거나 근본 원인 수정안에 아키텍처 변경 권한이 필요한 최후 수단, 여러 파일 리팩토링 | escalation-fixer |
| 코드 변경 후·PR 머지 전 스펙 준수와 코드 품질·보안·유지보수성 검토, 심각도별 이슈·수정 제안 | code-reviewer |
| 동작 변경의 완료 주장 전 작성자와 분리된 맥락에서 목표·스펙·diff·실행 증거를 검증하고 APPROVE / REQUEST_CHANGES / UNVERIFIED 판정 (읽기 전용) | adversarial-reviewer |
| 사용자 입력·인증/인가·API·민감 데이터 관련 코드 변경의 OWASP Top 10·시크릿·의존성 감사 (읽기 전용) | security-reviewer |
| Supabase/PostgreSQL SQL·마이그레이션 작성 또는 DB 성능 문제 시 인덱스·RLS·스키마 타입·N+1 검토 (읽기 전용, EXPLAIN ANALYZE 가능) | database-reviewer |
| 인증·결제·핵심 기능의 E2E 작성·유지·실행, 불안정한 테스트의 메모리 누수·콘솔 오류·네트워크 워터폴 진단 | e2e-runner |
| 비단순 코드 변경 완료 직후 독립 맥락에서 typecheck → lint → build → test 실행, 단순 import·타입 오류 수정 및 나머지 오류 분류 | verify-agent |
| 검증 통과 주장 후 주장된 모든 단계를 다시 실행하고 실제 종료 코드와 대조하는 독립 재검증 (읽기 전용) | skeptical-auditor |
| 데드 코드·미사용 exports·의존성 제거, 중복 통합·클린업 (피처 브랜치에서만) | refactor-cleaner |
| 코드 변경 후 실제 소스 기반 문서·코드맵·README·가이드 갱신, 경로·링크 검증 | doc-updater |

## 비슷한 에이전트의 경계

- `planner`는 구현 전 계획, `architect`는 아키텍처 판단, `doc-updater`는 코드 변경 후 문서·코드맵 갱신을 맡는다.
- `build-error-resolver`는 빌드·컴파일 오류의 최소 수정, `systematic-debugger`는 원인 불명의 재현 가능한 런타임 버그를 맡는다.
- `systematic-debugger`의 bisect가 불확정이거나 실패가 간헐적·환경 의존·다중 시스템이면 `rca-debugger`로 올린다.
- 제한된 수정이 실패하거나 `rca-debugger`의 수정안에 아키텍처 변경 권한이 필요하면 최후 수단인 `escalation-fixer`로 올린다.
- `code-reviewer`는 심각도별 품질 리뷰, `adversarial-reviewer`는 완료 전 변경 자체에 대한 독립 판정, `skeptical-auditor`는 이미 주장된 검증 통과의 재실행을 맡는다.
- `code-reviewer`의 전반적 품질 리뷰 중 보안 전용은 `security-reviewer`, DB 쿼리는 `database-reviewer`, 아키텍처 판단은 `architect`가 맡는다.
- `tdd-guide`는 테스트 우선 구현, `e2e-runner`는 E2E, `verify-agent`는 구현 완료 후 검증 파이프라인을 맡는다.
- `refactor-cleaner`는 데드 코드·의존성·중복 정리, 새 기능은 `tdd-guide`, 빌드 오류 수정은 `build-error-resolver`가 맡는다.

## 예외 (라우팅 스킵)

- 단순 질문/정보 요청 → 직접 답변
- 한 줄 수정/오타 → 직접 처리
- 이미 에이전트가 실행 중 → 중복 스폰 방지
- 사용자가 명시적으로 "에이전트 없이" 요청 → 직접 처리
- 서브에이전트 내부에서 실행 중 → 스킵 (재귀 방지)
