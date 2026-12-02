# L5 Review Pack — Backend Safety Texts & Crisis Patterns (`l10n-backend-safety`)

- **Scope:** Added `id`, `ko`, `ru`, `de`, and `am` to `crisisText`, `medicalEmergencyText`, `medicalEmergencyThirdPartyText`, and `crisisPatterns` in `backend/src/services/gemini.ts`, and added `sw`, `id`, `ko`, `ru`, `de`, and `am` to `languageNames` in `backend/src/services/liveCall.ts`.
- **Rules verified:** Literal, calm, plain wording; zero hardcoded emergency phone numbers; high-precision explicit-disclosure `crisisPatterns` with positive & negative unit tests; completeness check against `docs/l10n/languages.json`.

## Localized Safety Copy (`id`, `ko`, `ru`, `de`, `am`)

| Code | Map | Text |
|---|---|---|
| `id` | `crisisText` | Saya senang kamu menceritakannya. Hidupmu berharga, dan kamu tidak harus menghadapi ini sendirian. Jika kamu dalam bahaya langsung, hubungi layanan darurat setempat sekarang jika aman untuk melakukannya, atau hubungi orang tepercaya atau layanan konseling krisis setempat. |
| `id` | `medicalEmergencyText` | Ini mungkin keadaan darurat medis. Hubungi layanan darurat setempat sekarang, atau minta bantuan orang di dekatmu. |
| `id` | `medicalEmergencyThirdPartyText` | Ini mungkin keadaan darurat medis. Hubungi layanan darurat setempat untuk orang tersebut sekarang. |
| `ko` | `crisisText` | 말해 주셔서 감사합니다. 당신의 생명은 소중합니다. 지금 당장 위험한 상황이고 안전하게 연락할 수 있다면 즉시 지역 응급 서비스에 연락하세요. 가능하다면 곁에 있어 줄 수 있는 믿을 수 있는 사람에게 연락해 보세요. 지역 위기 상담 전화에서도 지금 도움을 받을 수 있습니다. |
| `ko` | `medicalEmergencyText` | 응급 의료 상황일 수 있습니다. 지금 즉시 지역 응급 서비스에 연락하거나 주변 사람에게 도움을 요청하세요. |
| `ko` | `medicalEmergencyThirdPartyText` | 응급 의료 상황일 수 있습니다. 지금 즉시 그분을 위해 지역 응급 서비스에 연락하세요. |
| `ru` | `crisisText` | Я рад, что ты сказал об этом. Твоя жизнь важна. Если ты сейчас в непосредственной опасности и это безопасно сделать, немедленно обратитесь в местные экстренные службы. Если можешь, свяжись с человеком, которому доверяешь, чтобы он был рядом. Местная линия кризисной помощи также может поддержать тебя прямо сейчас. |
| `ru` | `medicalEmergencyText` | Это может быть неотложная медицинская ситуация. Пожалуйста, немедленно обратитесь в местные экстренные службы или попросите кого-нибудь рядом помочь вам. |
| `ru` | `medicalEmergencyThirdPartyText` | Это может быть неотложная медицинская ситуация. Пожалуйста, немедленно обратитесь в местные экстренные службы для этого человека. |
| `de` | `crisisText` | Ich bin froh, dass du mir das gesagt hast. Dein Leben zählt. Wenn du in unmittelbarer Gefahr bist und es sicher möglich ist, kontaktiere jetzt den örtlichen Notruf. Wenn du kannst, wende dich an eine vertraute Person, die bei dir sein kann. Auch eine örtliche Krisen-Helpline kann dich jetzt unterstützen. |
| `de` | `medicalEmergencyText` | Dies könnte ein medizinischer Notfall sein. Bitte kontaktieren Sie jetzt den örtlichen Notruf oder bitten Sie jemanden in Ihrer Nähe um Hilfe. |
| `de` | `medicalEmergencyThirdPartyText` | Dies könnte ein medizinischer Notfall sein. Bitte kontaktieren Sie jetzt den örtlichen Notruf für diese Person. |
| `am` | `crisisText` | ስለነገሩኝ አመሰግናለሁ። ሕይወትዎ ዋጋ አለው። አሁን በአስቸኳይ አደጋ ውስጥ ከሆኑና በደህና ማድረግ ከቻሉ፣ ወዲያውኑ የአካባቢውን የአደጋ ጊዜ አገልግሎት ያግኙ። ከቻሉ አብሮዎት ሊሆን የሚችል የሚያምኑትን ሰው ያግኙ። የአካባቢ የቀውስ እርዳታ መስመርም አሁን ሊረዳዎት ይችላል። |
| `am` | `medicalEmergencyText` | ይህ የሕክምና አደጋ ሊሆን ይችላል። እባክዎ አሁን የአካባቢውን የአደጋ ጊዜ አገልግሎት ያግኙ፣ ወይም በአቅራቢያዎ ያለውን ሰው እርዳታ ይጠይቁ። |
| `am` | `medicalEmergencyThirdPartyText` | ይህ የሕክምና አደጋ ሊሆን ይችላል። እባክዎ አሁን ለእነሱ የአካባቢውን የአደጋ ጊዜ አገልግሎት ያግኙ። |

> Note (`ru` `crisisText` `REVIEW`): In `backend/src/services/gemini.ts`, `crisisText.ru` uses consistent warm `ты` (`обратись`) throughout; verify `ты` vs `вы` preference for crisis copy in L5.

## Live Call `languageNames` Additions
- `sw`: `Swahili`
- `id`: `Indonesian`
- `ko`: `Korean`
- `ru`: `Russian`
- `de`: `German`
- `am`: `Amharic`
