# L5 Review Pack — Backend Safety Texts & Crisis Patterns (`l10n-backend-safety`)

- **Scope:** Added `id`, `ko`, `ru`, `de`, and `am` to `crisisText`, `medicalEmergencyText`, `medicalEmergencyThirdPartyText`, and `crisisPatterns` in `backend/src/services/gemini.ts`, and added `sw`, `id`, `ko`, `ru`, `de`, and `am` to `languageNames` in `backend/src/services/liveCall.ts`.
- **Rules verified:** Literal, calm, plain wording; zero hardcoded emergency phone numbers; high-precision explicit-disclosure `crisisPatterns` with positive & negative unit tests; completeness check against `docs/l10n/languages.json`.

## Localized Safety Copy (`id`, `ko`, `ru`, `de`, `am`)

| Code | Map | Text |
|---|---|---|
| `id` | `crisisText` | Saya senang kamu menceritakannya. Hidupmu berharga. Jika kamu berada dalam bahaya langsung, hubungi layanan darurat setempat sekarang jika aman melakukannya. Jika bisa, hubungi seseorang yang aman yang dapat menemanimu. Saluran bantuan krisis setempat juga dapat membantumu sekarang. |
| `id` | `medicalEmergencyText` | Ini mungkin keadaan darurat medis. Tolong hubungi layanan darurat setempat sekarang, atau minta bantuan orang di dekatmu. |
| `id` | `medicalEmergencyThirdPartyText` | Ini mungkin keadaan darurat medis. Tolong hubungi layanan darurat setempat untuk orang tersebut sekarang. |
| `ko` | `crisisText` | 말씀해 주셔서 다행입니다. 당신의 생명은 소중합니다. 당장 위험한 상황이고 안전하게 할 수 있다면 지금 바로 지역 응급 서비스에 연락하세요. 가능하다면 곁에 있어 줄 수 있는 안전한 사람에게 연락해 보세요. 지역 위기 상담 전화에서도 지금 도움을 받을 수 있습니다. |
| `ko` | `medicalEmergencyText` | 응급 의료 상황일 수 있습니다. 지금 즉시 지역 응급 서비스에 연락하거나 주변 사람에게 도움을 요청하세요. |
| `ko` | `medicalEmergencyThirdPartyText` | 응급 의료 상황일 수 있습니다. 지금 즉시 그분을 위해 지역 응급 서비스에 연락하세요. |
| `ru` | `crisisText` | Хорошо, что вы сказали мне об этом. Ваша жизнь важна. Если вы сейчас в непосредственной опасности и это безопасно сделать, немедленно обратитесь в местные экстренные службы. Если можете, свяжитесь с человеком, с которым вы в безопасности, чтобы он был рядом. Местная линия кризисной помощи также может поддержать вас прямо сейчас. |
| `ru` | `medicalEmergencyText` | Это может быть неотложная медицинская ситуация. Пожалуйста, немедленно обратитесь в местные экстренные службы или попросите кого-нибудь рядом помочь вам. |
| `ru` | `medicalEmergencyThirdPartyText` | Это может быть неотложная медицинская ситуация. Пожалуйста, немедленно обратитесь в местные экстренные службы для этого человека. |
| `de` | `crisisText` | Ich bin froh, dass du mir das gesagt hast. Dein Leben zählt. Wenn du in unmittelbarer Gefahr bist und es sicher möglich ist, kontaktiere jetzt örtliche Notdienste. Wenn du kannst, wende dich an jemanden, bei dem du sicher bist und der bei dir sein kann. Auch eine örtliche Krisenhilfe kann dich jetzt unterstützen. |
| `de` | `medicalEmergencyText` | Dies könnte ein medizinischer Notfall sein. Bitte kontaktieren Sie jetzt örtliche Notdienste oder bitten Sie jemanden in Ihrer Nähe um Hilfe. |
| `de` | `medicalEmergencyThirdPartyText` | Dies könnte ein medizinischer Notfall sein. Bitte kontaktieren Sie jetzt örtliche Notdienste für diese Person. |
| `am` | `crisisText` | ስለነገሩኝ ደስ ብሎኛል። ሕይወትዎ ዋጋ አለው። አሁን በአስቸኳይ አደጋ ውስጥ ከሆኑና በደህና ማድረግ ከቻሉ፣ ወዲያውኑ የአካባቢውን የአደጋ ጊዜ አገልግሎት ያግኙ። ከቻሉ አብሮዎት ሊሆን የሚችል ደህና የሆነ ሰው ያግኙ። የአካባቢ የቀውስ እርዳታ መስመርም አሁን ሊረዳዎት ይችላል። |
| `am` | `medicalEmergencyText` | ይህ የሕክምና አደጋ ሊሆን ይችላል። እባክዎ አሁን የአካባቢውን የአደጋ ጊዜ አገልግሎት ያግኙ፣ ወይም በአቅራቢያዎ ያለውን ሰው እርዳታ ይጠይቁ። |
| `am` | `medicalEmergencyThirdPartyText` | ይህ የሕክምና አደጋ ሊሆን ይችላል። እባክዎ አሁን ለእነሱ የአካባቢውን የአደጋ ጊዜ አገልግሎት ያግኙ። |

> Note (`ru` `crisisText`): `backend/src/services/gemini.ts` uses consistent polite `вы` (`вы сказали`, `обратитесь`, `поддержать вас`) throughout.

## Live Call `languageNames` Additions
- `sw`: `Swahili`
- `id`: `Indonesian`
- `ko`: `Korean`
- `ru`: `Russian`
- `de`: `German`
- `am`: `Amharic`
