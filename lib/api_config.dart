class ApiConfig {
static const bool useLocalServer = true;
static const String baseUrl = useLocalServer
    ? 'http://10.62.118.167:3000' // IP เครื่องปาย
    //? 'http://10.124.162.154:3000'//
    : 'https://remotion-backend-czpr.onrender.com';
}
